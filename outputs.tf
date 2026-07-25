output "cluster_name" {
  description = "ECS cluster name"
  value       = module.ecs.cluster_name
}

output "service_name" {
  description = "ECS service name"
  value       = aws_ecs_service.app.name
}

output "bucket" {
  description = "S3 bucket name"
  value       = module.s3_bucket.s3_bucket_id
}

output "file_system_arn" {
  description = "S3 Files file system ARN"
  value       = aws_s3files_file_system.this.arn
}

output "log_group" {
  description = "CloudWatch log group name"
  value       = aws_cloudwatch_log_group.app.name
}

output "cmd_logs" {
  description = "Stream task logs in real time"
  value       = "aws logs tail ${aws_cloudwatch_log_group.app.name} --follow"
}

output "cmd_s3_verify" {
  description = "Verify S3 sync (wait ~65s after WRITE OK)"
  value       = "aws s3 ls s3://${module.s3_bucket.s3_bucket_id}/lab/test/"
}
