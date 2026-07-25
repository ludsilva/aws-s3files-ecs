variable "container_image" {
  description = "Container image published on Docker Hub or ECR Public"
  type        = string
}

variable "debug_hold_on_fail" {
  description = "If true, keeps the container alive on failure for inspection via ECS Exec (aws ecs execute-command)"
  type        = bool
  default     = false
}
