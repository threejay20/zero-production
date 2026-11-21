output "interruption_queue_name" {
  description = "Read by the platform layer, which passes it to the Karpenter chart as settings.interruptionQueue."
  value       = aws_sqs_queue.interruption.name
}

output "interruption_queue_arn" {
  description = "Needed by the controller's IAM policy, which is not written yet."
  value       = aws_sqs_queue.interruption.arn
}
