output "interruption_queue_name" {
  description = "Read by the platform layer, which passes it to the Karpenter chart as settings.interruptionQueue."
  value       = aws_sqs_queue.interruption.name
}

output "interruption_queue_arn" {
  description = "The queue's full identifier. The controller's interruption permission list is scoped to this exact ARN."
  value       = aws_sqs_queue.interruption.arn
}

output "controller_role_arn" {
  description = "The role the controller wears. Nothing needs to be told this: the binding lives in AWS, so the Helm release does not annotate the service account with it. Exported because the first question when the controller cannot reach AWS is which role it was actually given."
  value       = aws_iam_role.controller.arn
}
