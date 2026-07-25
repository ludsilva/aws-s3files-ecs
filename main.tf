data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"

  name = "vpc-s3-files-demo"
  cidr = "10.0.0.0/16"

  azs             = ["us-east-1a", "us-east-1b"]
  private_subnets = ["10.0.1.0/24", "10.0.2.0/24"]
  public_subnets  = ["10.0.101.0/24", "10.0.102.0/24"]

  enable_nat_gateway = true
  single_nat_gateway = true
}

module "s3_bucket" {
  source  = "terraform-aws-modules/s3-bucket/aws"
  version = "5.14.0"

  bucket        = "my-blog-s3-files-demo"
  force_destroy = true
}

# Outside the module to enforce destroy order: file_system → versioning → bucket
resource "aws_s3_bucket_versioning" "this" {
  bucket = module.s3_bucket.s3_bucket_id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_iam_role" "s3files_service" {
  name = "s3files-service-role-demo"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowS3FilesAssumeRole"
      Effect    = "Allow"
      Principal = { Service = "elasticfilesystem.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = {
          "aws:SourceAccount" = data.aws_caller_identity.current.account_id
        }
        ArnLike = {
          "aws:SourceArn" = "arn:aws:s3files:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:file-system/*"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "s3files_service_bucket" {
  name = "s3files-bucket-and-eventbridge-access"
  role = aws_iam_role.s3files_service.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "S3BucketPermissions"
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:ListBucketVersions"]
        Resource = module.s3_bucket.s3_bucket_arn
      },
      {
        Sid    = "S3ObjectPermissions"
        Effect = "Allow"
        Action = [
          "s3:AbortMultipartUpload",
          "s3:DeleteObject*",
          "s3:GetObject*",
          "s3:List*",
          "s3:PutObject*"
        ]
        Resource = "${module.s3_bucket.s3_bucket_arn}/*"
      },
      {
        Sid    = "EventBridgeManage"
        Effect = "Allow"
        Action = [
          "events:DeleteRule",
          "events:DisableRule",
          "events:EnableRule",
          "events:PutRule",
          "events:PutTargets",
          "events:RemoveTargets"
        ]
        Condition = {
          StringEquals = {
            "events:ManagedBy" = "elasticfilesystem.amazonaws.com"
          }
        }
        Resource = "arn:aws:events:*:*:rule/DO-NOT-DELETE-S3-Files*"
      },
      {
        Sid    = "EventBridgeRead"
        Effect = "Allow"
        Action = [
          "events:DescribeRule",
          "events:ListRuleNamesByTarget",
          "events:ListRules",
          "events:ListTargetsByRule"
        ]
        Resource = "arn:aws:events:*:*:rule/*"
      }
    ]
  })
}

resource "aws_s3_bucket_policy" "s3files_access" {
  bucket = module.s3_bucket.s3_bucket_id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowS3FilesServiceAccess"
        Effect = "Allow"
        Principal = {
          AWS = aws_iam_role.s3files_service.arn
        }
        Action = [
          "s3:ListBucket",
          "s3:ListBucketVersions",
          "s3:GetObject",
          "s3:GetObjectVersion",
          "s3:PutObject",
          "s3:DeleteObject",
          "s3:DeleteObjectVersion",
          "s3:AbortMultipartUpload"
        ]
        Resource = [
          module.s3_bucket.s3_bucket_arn,
          "${module.s3_bucket.s3_bucket_arn}/*"
        ]
      }
    ]
  })
}

# Creates the "lab/" prefix in the bucket before the file system
resource "aws_s3_object" "lab_prefix" {
  bucket  = module.s3_bucket.s3_bucket_id
  key     = "lab/.keep"
  content = ""
}

resource "aws_s3files_file_system" "this" {
  bucket                = module.s3_bucket.s3_bucket_arn
  role_arn              = aws_iam_role.s3files_service.arn
  accept_bucket_warning = true

  depends_on = [aws_s3_bucket_versioning.this, aws_s3_object.lab_prefix]
}

resource "aws_security_group" "s3_files" {
  name        = "s3files-nfs-endpoint"
  description = "Allows NFS traffic (port 2049) from the ECS task"
  vpc_id      = module.vpc.vpc_id

  ingress {
    from_port       = 2049
    to_port         = 2049
    protocol        = "tcp"
    security_groups = [aws_security_group.ecs_task.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_s3files_mount_target" "this" {
  for_each = {
    "us-east-1a" = module.vpc.private_subnets[0]
    "us-east-1b" = module.vpc.private_subnets[1]
  }

  file_system_id  = aws_s3files_file_system.this.id
  subnet_id       = each.value
  security_groups = [aws_security_group.s3_files.id]
}

# Polls each mount target status, prevents the ECS Service from starting tasks before the volume is available to mount
resource "null_resource" "wait_for_mount_targets" {
  for_each   = aws_s3files_mount_target.this
  depends_on = [aws_s3files_mount_target.this, aws_s3_object.lab_prefix]

  triggers = {
    mount_target_id = each.value.id
  }

  provisioner "local-exec" {
    command = <<-EOT
      for i in $(seq 1 30); do
        STATE=$(aws s3files list-mount-targets \
          --file-system-id "${aws_s3files_file_system.this.id}" \
          --region "${data.aws_region.current.region}" \
          --query "mountTargets[?mountTargetId=='${each.value.id}'].status | [0]" \
          --output text 2>/dev/null || echo "pending")
        echo "Mount target ${each.value.id}: $STATE (attempt $i/30)"
        if [ "$STATE" = "available" ]; then
          exit 0
        fi
        sleep 10
      done
      echo "Mount target ${each.value.id} did not become 'available' in time" >&2
      exit 1
    EOT
  }
}

resource "aws_iam_role" "ecs_exec" {
  name = "ecs-exec-role-s3-files-demo"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_exec_managed" {
  role       = aws_iam_role.ecs_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role" "ecs_task" {
  name = "ecs-task-role-s3-files-demo"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_task_s3files_client" {
  role       = aws_iam_role.ecs_task.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonS3FilesClientFullAccess"
}

resource "aws_iam_role_policy" "ecs_task_exec_ssm" {
  name = "ecs-exec-ssm-messages"
  role = aws_iam_role.ecs_task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "SsmMessagesForEcsExec"
        Effect = "Allow"
        Action = [
          "ssmmessages:CreateControlChannel",
          "ssmmessages:CreateDataChannel",
          "ssmmessages:OpenControlChannel",
          "ssmmessages:OpenDataChannel"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_role_policy" "ecs_task_s3_rw" {
  name = "s3-direct-read-write"
  role = aws_iam_role.ecs_task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "S3FilesMountAccess"
        Effect   = "Allow"
        Action   = ["s3files:ClientMount", "s3files:ClientWrite"]
        Resource = aws_s3files_file_system.this.arn
      },
      {
        # The mount helper accesses S3 directly to optimize reads
        Sid    = "S3ObjectReadWriteAccess"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:GetObjectVersion",
          "s3:PutObject",
          "s3:DeleteObject",
          "s3:AbortMultipartUpload"
        ]
        Resource = "${module.s3_bucket.s3_bucket_arn}/*"
      },
      {
        Sid      = "S3BucketListAccess"
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = module.s3_bucket.s3_bucket_arn
      }
    ]
  })
}

module "ecs" {
  source  = "terraform-aws-modules/ecs/aws"
  version = "~> 6.0"

  cluster_name = "ecs-s3-files-cluster"
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "/ecs/app-s3-files"
  retention_in_days = 7
}

resource "aws_security_group" "ecs_task" {
  name        = "ecs-task-s3files-demo"
  description = "Open egress for DNS, ECR, CloudWatch, NFS and S3"
  vpc_id      = module.vpc.vpc_id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_ecs_task_definition" "app" {
  family                   = "app-s3-files"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.ecs_exec.arn
  task_role_arn            = aws_iam_role.ecs_task.arn

  volume {
    name = "s3-storage"

    s3files_volume_configuration {
      file_system_arn = aws_s3files_file_system.this.arn
      root_directory  = "/lab"
    }
  }

  container_definitions = jsonencode([
    {
      name      = "s3files-lab"
      image     = var.container_image
      essential = true

      environment = [
        { name = "MOUNT_PATH", value = "/mnt" },
        { name = "S3_BUCKET", value = module.s3_bucket.s3_bucket_id },
        { name = "S3_PREFIX", value = "lab" },
        { name = "SYNC_WAIT_SECONDS", value = "65" },
        { name = "DEBUG_HOLD_ON_FAIL", value = tostring(var.debug_hold_on_fail) }
      ]

      mountPoints = [
        {
          sourceVolume  = "s3-storage"
          containerPath = "/mnt"
          readOnly      = false
        }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.app.name
          "awslogs-region"        = data.aws_region.current.region
          "awslogs-stream-prefix" = "ecs"
        }
      }
    }
  ])
}

resource "aws_ecs_service" "app" {
  name                   = "app-s3-files-service"
  cluster                = module.ecs.cluster_arn
  task_definition        = aws_ecs_task_definition.app.arn
  desired_count          = 1
  launch_type            = "FARGATE"
  platform_version       = "LATEST"
  enable_execute_command = true

  network_configuration {
    subnets          = module.vpc.private_subnets
    security_groups  = [aws_security_group.ecs_task.id]
    assign_public_ip = false
  }

  depends_on = [null_resource.wait_for_mount_targets]
}
