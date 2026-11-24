# What the Karpenter controller is allowed to do in AWS.
#
# The six permission lists below are transcribed from the CloudFormation
# template AWS publishes with Karpenter v1.15.3, statement for statement, in
# the same order. They are split six ways because that is how the published
# template splits them; merged into one, the document would also run near the
# size limit IAM puts on a single policy.
#
# Five are kept as files under policies/, so that they can be read against the
# published template line by line. The sixth is short and is written inline;
# the comment above it says why.
#
# The names are ours, not AWS's. The template writes
# KarpenterControllerNodeLifecyclePolicy-<cluster>; this platform writes
# <cluster>-karpenter-node-lifecycle, so that everything in the IAM console
# sorts under the cluster it belongs to. The statements inside are unchanged.
#
# The template does NOT contain the controller's own role. It assumes the role
# is created by eksctl, which binds it the older way, through the cluster's
# OIDC provider. This platform uses Pod Identity instead, per ADR-0022, so the
# role and the binding are written here.

data "aws_partition" "current" {}

data "aws_caller_identity" "current" {}

# Who may wear this role. Same shape as the load balancer controller's, for
# the same reasons: Pod Identity has its own service name, and it needs
# sts:TagSession because AWS tags the session with the cluster, the namespace
# and the service account. Leave TagSession out and everything looks correct
# from the AWS side while the controller never receives credentials.
resource "aws_iam_role" "controller" {
  name = "${var.name}-karpenter"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "pods.eks.amazonaws.com"
      }
      Action = [
        "sts:AssumeRole",
        "sts:TagSession",
      ]
    }]
  })

  tags = var.tags
}

# 1. Node lifecycle: start machines, tag them, stop them.
#
# Every statement in here is bounded by a tag, not by a name. Karpenter may
# terminate an instance carrying kubernetes.io/cluster/<this cluster>; it may
# not touch anything else in the account. That is the whole reason the
# discovery tags in ADR-0023 and in this module's main.tf matter: they are not
# labels for humans, they are the boundary of this role.
resource "aws_iam_policy" "node_lifecycle" {
  name        = "${var.name}-karpenter-node-lifecycle"
  description = "Karpenter: create, tag and terminate nodes for ${var.name}"

  policy = templatefile("${path.module}/policies/node-lifecycle.json.tftpl", {
    partition    = data.aws_partition.current.partition
    region       = var.region
    cluster_name = var.name
  })

  tags = var.tags
}

# 2. IAM integration: hand the node role to the machines it starts.
#
# A machine cannot give itself permissions, so something has to attach the
# node role to it. iam:PassRole is that act, and it is the most dangerous
# permission in this module: a role that can pass any role to EC2 can start a
# machine wearing administrator. It is scoped to one role ARN for that reason.
resource "aws_iam_policy" "iam_integration" {
  name        = "${var.name}-karpenter-iam-integration"
  description = "Karpenter: pass the node role to the instances it launches for ${var.name}"

  policy = templatefile("${path.module}/policies/iam-integration.json.tftpl", {
    partition     = data.aws_partition.current.partition
    region        = var.region
    account_id    = data.aws_caller_identity.current.account_id
    cluster_name  = var.name
    node_role_arn = var.node_role_arn
  })

  tags = var.tags
}

# 3. EKS integration: read this one cluster's description.
#
# Karpenter needs the API server address and the cluster's certificate
# authority to write the bootstrap script for a new machine. One action, one
# cluster ARN.
resource "aws_iam_policy" "eks_integration" {
  name        = "${var.name}-karpenter-eks-integration"
  description = "Karpenter: read ${var.name}'s cluster description"

  policy = templatefile("${path.module}/policies/eks-integration.json.tftpl", {
    partition    = data.aws_partition.current.partition
    region       = var.region
    account_id   = data.aws_caller_identity.current.account_id
    cluster_name = var.name
  })

  tags = var.tags
}

# 4. Interruption: read and delete messages from the queue in main.tf.
#
# Scoped to that one queue's ARN, which is why this one needs no cluster name:
# the ARN already says which cluster it belongs to.
#
# This is the only one of the six written inline rather than from a template.
# Terraform does not know a new queue's ARN until the queue exists, so this
# policy prints as "known after apply" in the plan whichever way it is
# written. Inline at least puts the three actions somewhere they can be read
# without opening a second file.
resource "aws_iam_policy" "interruption" {
  name        = "${var.name}-karpenter-interruption"
  description = "Karpenter: read interruption warnings for ${var.name}"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "AllowInterruptionQueueActions"
      Effect = "Allow"
      Action = [
        "sqs:DeleteMessage",
        "sqs:GetQueueUrl",
        "sqs:ReceiveMessage",
      ]
      Resource = aws_sqs_queue.interruption.arn
    }]
  })

  tags = var.tags
}

# 5. Zonal shift: read whether AWS has moved traffic out of a zone.
#
# Read only, and only for this cluster. Karpenter uses it to avoid launching
# into a zone AWS has already decided to drain.
resource "aws_iam_policy" "zonal_shift" {
  name        = "${var.name}-karpenter-zonal-shift"
  description = "Karpenter: read zonal shift status for ${var.name}"

  policy = templatefile("${path.module}/policies/zonal-shift.json.tftpl", {
    partition    = data.aws_partition.current.partition
    region       = var.region
    account_id   = data.aws_caller_identity.current.account_id
    cluster_name = var.name
  })

  tags = var.tags
}

# 6. Resource discovery: look up what exists and what it costs.
#
# This is the only one of the six that is not bounded by cluster. It cannot be:
# Karpenter has to read the catalogue of instance types, the current Spot
# prices and the published image identifiers before it can decide what to
# launch, and none of that belongs to a cluster. It is bounded instead by
# being read-only and by region.
resource "aws_iam_policy" "resource_discovery" {
  name        = "${var.name}-karpenter-resource-discovery"
  description = "Karpenter: read instance types, prices and images in ${var.region}"

  policy = templatefile("${path.module}/policies/resource-discovery.json.tftpl", {
    partition  = data.aws_partition.current.partition
    region     = var.region
    account_id = data.aws_caller_identity.current.account_id
  })

  tags = var.tags
}

# Attach all six. The map keys are the identity of each attachment in
# Terraform's state, the same way the event rule keys are in main.tf.
resource "aws_iam_role_policy_attachment" "controller" {
  for_each = {
    "node-lifecycle"     = aws_iam_policy.node_lifecycle.arn
    "iam-integration"    = aws_iam_policy.iam_integration.arn
    "eks-integration"    = aws_iam_policy.eks_integration.arn
    "interruption"       = aws_iam_policy.interruption.arn
    "zonal-shift"        = aws_iam_policy.zonal_shift.arn
    "resource-discovery" = aws_iam_policy.resource_discovery.arn
  }

  role       = aws_iam_role.controller.name
  policy_arn = each.value
}

# The line that decides which pods get this role: this cluster, this
# namespace, this service account. The Helm release in the platform layer has
# to create a service account with exactly this name, or the binding matches
# nothing and the controller runs with the worker's permissions instead.
#
# cluster_name comes in as a reference to the eks module rather than being
# built from var.name, even though the text is identical. Terraform works out
# build order from references, not from strings: with var.name this would be a
# plain string and Terraform would be free to create the association before
# the cluster exists.
resource "aws_eks_pod_identity_association" "controller" {
  cluster_name    = var.cluster_name
  namespace       = "kube-system"
  service_account = "karpenter"
  role_arn        = aws_iam_role.controller.arn

  tags = var.tags
}
