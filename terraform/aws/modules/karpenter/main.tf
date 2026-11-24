# What Karpenter needs from AWS. The controller itself lives in the platform
# layer, because it is a Helm release into a cluster that must already exist.
# See ADR-0024. Its permissions are in iam.tf, next to this file.

# EKS creates this security group, not us, so nothing of ours manages its tags
# and aws_ec2_tag has no second owner to fight. That is the difference from
# ADR-0023, where the same resource was rejected for the subnets because
# aws_subnet already owned them.
resource "aws_ec2_tag" "cluster_security_group_discovery" {
  resource_id = var.cluster_security_group_id
  key         = "karpenter.sh/discovery"
  value       = var.name
}

# AWS warns Karpenter before a node goes away, through this queue. Without it
# Karpenter finds out when the node stops answering, which on Spot means
# roughly two minutes of warning thrown away.
#
# Five minutes of retention because a warning nobody acted on in five minutes
# is about a node that has already gone.
resource "aws_sqs_queue" "interruption" {
  name                      = "${var.name}-karpenter"
  message_retention_seconds = 300
  sqs_managed_sse_enabled   = true

  tags = merge(var.tags, { Name = "${var.name}-karpenter" })
}

# Who may put messages in this queue, and who may not.
#
# The first statement is the point of the queue: EventBridge is allowed to
# send. The second is the part that is easy to leave out. A queue policy
# allowing one thing does not forbid everything else, because other grants can
# exist elsewhere, in an IAM role or a policy added later. This statement is an
# explicit Deny on any use of the queue that did not arrive over TLS, and in
# IAM an explicit Deny cannot be overridden by any Allow anywhere. It costs
# nothing and it closes a door that cannot be reopened by accident.
resource "aws_sqs_queue_policy" "interruption" {
  queue_url = aws_sqs_queue.interruption.url

  policy = jsonencode({
    Version = "2012-10-17"
    Id      = "EC2InterruptionPolicy"
    Statement = [
      {
        Sid    = "AllowEventBridgeToSend"
        Effect = "Allow"
        Principal = {
          Service = ["events.amazonaws.com", "sqs.amazonaws.com"]
        }
        Action   = "sqs:SendMessage"
        Resource = aws_sqs_queue.interruption.arn
      },
      {
        Sid       = "DenyHTTP"
        Effect    = "Deny"
        Principal = "*"
        Action    = "sqs:*"
        Resource  = aws_sqs_queue.interruption.arn
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      },
    ]
  })
}

# The five things AWS will tell us about. Spot reclaim and rebalance are the
# ones that matter for cost; the other three cover a node going away for
# reasons nobody chose.
#
# These keys are hyphenated because they end up inside AWS resource names, and
# everything else in this platform is hyphenated. They are also the identity of
# each rule in Terraform's state, so renaming one later is a delete and a
# create rather than a rename.
locals {
  interruption_events = {
    "spot-interruption" = {
      source      = "aws.ec2"
      detail_type = "EC2 Spot Instance Interruption Warning"
    }
    "rebalance" = {
      source      = "aws.ec2"
      detail_type = "EC2 Instance Rebalance Recommendation"
    }
    "instance-state-change" = {
      source      = "aws.ec2"
      detail_type = "EC2 Instance State-change Notification"
    }
    "capacity-reservation" = {
      source      = "aws.ec2"
      detail_type = "EC2 Capacity Reservation Instance Interruption Warning"
    }
    "scheduled-change" = {
      source      = "aws.health"
      detail_type = "AWS Health Event"
    }
  }
}

# These rules match events for the WHOLE ACCOUNT, which looks like a mistake and
# is what the published template does. Nothing in the event identifies which
# cluster an instance belongs to, so the filtering happens in Karpenter: it
# ignores any instance that is not one of its own.
resource "aws_cloudwatch_event_rule" "interruption" {
  for_each = local.interruption_events

  name        = "${var.name}-karpenter-${each.key}"
  description = "Tell ${var.name}'s Karpenter about ${each.value.detail_type}"

  event_pattern = jsonencode({
    source        = [each.value.source]
    "detail-type" = [each.value.detail_type]
  })

  tags = var.tags
}

resource "aws_cloudwatch_event_target" "interruption" {
  for_each = local.interruption_events

  rule      = aws_cloudwatch_event_rule.interruption[each.key].name
  target_id = "KarpenterInterruptionQueueTarget"
  arn       = aws_sqs_queue.interruption.arn
}
