# Amazon S3 Files - ECS Fargate Lab

Terraform code that provisions an ECS Fargate task with an Amazon S3 Files volume, demonstrating how to mount an S3 bucket prefix as a POSIX filesystem directly in a container.

## What this provisions

- VPC with private and public subnets across two availability zones (us-east-1a, us-east-1b)
- S3 bucket with versioning enabled (required by S3 Files)
- S3 Files file system and one mount target per AZ
- IAM roles for S3 Files service, ECS execution and ECS task
- ECS Fargate cluster, task definition and service with the S3 Files volume configured
- CloudWatch log group (`/ecs/app-s3-files`, 7-day retention)

## Prerequisites

- Terraform >= 1.8.0
- AWS CLI >= 2.34.56 (required for `aws s3files` commands used during provisioning)
- IAM permissions: VPC, ECS, IAM, S3, S3 Files, CloudWatch Logs
- A container image published on Docker Hub or ECR Public

## Variables

| Variable | Type | Default | Description |
|---|---|---|---|
| `container_image` | `string` | — | Container image to run in the Fargate task |
| `debug_hold_on_fail` | `bool` | `false` | Keeps the container alive on mount failure for ECS Exec inspection |
