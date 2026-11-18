# Pod identities. Without these, every pod on a worker shares that worker's
# AWS permissions, which is the gap ADR-0020 recorded. See ADR-0022.

# The agent that hands credentials to pods. Without it an association exists
# in AWS and nothing inside the cluster can use it.
resource "aws_eks_addon" "pod_identity" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "eks-pod-identity-agent"

  tags = var.tags

  # Terraform works out build order from references, and this addon only
  # references the cluster. It runs as a DaemonSet, so it needs workers,
  # and nothing above says so.
  depends_on = [aws_eks_node_group.this]
}

# The published permission list, vendored here because AWS does not offer it
# as a managed policy. Change the JSON file and the version variable together.
resource "aws_iam_policy" "load_balancer_controller" {
  name        = "${var.name}-load-balancer-controller"
  description = "Published permission list for AWS Load Balancer Controller ${var.load_balancer_controller_version}"
  policy      = file("${path.module}/policies/aws-load-balancer-controller.json")

  tags = var.tags
}

# Who may wear this role. Pod Identity uses its own service name, and needs
# sts:TagSession because AWS tags the session with the cluster, namespace and
# service account.
resource "aws_iam_role" "load_balancer_controller" {
  name = "${var.name}-load-balancer-controller"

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

resource "aws_iam_role_policy_attachment" "load_balancer_controller" {
  role       = aws_iam_role.load_balancer_controller.name
  policy_arn = aws_iam_policy.load_balancer_controller.arn
}

# The line that decides which pods get the role: this cluster, this namespace,
# this service account. Nothing else in the cluster matches.
resource "aws_eks_pod_identity_association" "load_balancer_controller" {
  cluster_name    = aws_eks_cluster.this.name
  namespace       = "kube-system"
  service_account = "aws-load-balancer-controller"
  role_arn        = aws_iam_role.load_balancer_controller.arn

  tags = var.tags
}