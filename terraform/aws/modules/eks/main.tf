# The badge the control plane wears. AWS runs the control plane, but it acts
# inside our account, and nothing may act in an account without a role.
resource "aws_iam_role" "cluster" {
  name = "${var.name}-eks-cluster"

  # WHO may wear this badge: only the EKS service.
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "eks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = var.tags
}

# WHAT the badge allows: a permission list AWS maintains for EKS control planes.
resource "aws_iam_role_policy_attachment" "cluster" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

# The control plane itself. AWS runs the API server and etcd across three
# zones. We say which version, which badge, and which subnets it may use.
resource "aws_eks_cluster" "this" {
  name     = var.name
  version  = var.kubernetes_version
  role_arn = aws_iam_role.cluster.arn

  vpc_config {
    subnet_ids = var.subnet_ids

    # Workers reach the API over a private path inside the VPC, not out through
    # the NAT gateway and back in.
    endpoint_private_access = true

    # People and pipelines still come in from outside, but only from approved
    # address ranges. Credentials are the second lock; this is the first.
    endpoint_public_access = true
    public_access_cidrs    = var.api_public_access_cidrs
  }

  # Without this the default is EXTENDED: when the version leaves standard
  # support, AWS keeps it running at about six times the price. STANDARD
  # upgrades the cluster instead of quietly raising the bill.
  upgrade_policy {
    support_type = "STANDARD"
  }

  # The badge must have its permissions before the cluster tries to use it.
  depends_on = [aws_iam_role_policy_attachment.cluster]

  tags = var.tags
}

# The badge the workers wear. We run the workers, and a new machine may do
# nothing in the account until it has a role.
#
# This role is assumed by the EC2 instances that make up the EKS worker nodes.
resource "aws_iam_role" "node" {
  name = "${var.name}-eks-node"

  # WHO may wear this badge: only EC2 machines.
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = var.tags
}

# WHAT the worker badge allows. Three permission lists: join the cluster, give
# pods real addresses from the subnet, and pull container images.
resource "aws_iam_role_policy_attachment" "node" {
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
  ])

  role       = aws_iam_role.node.name
  policy_arn = each.value
}

# The workers. AWS starts, stops and replaces machines to keep the count
# between the minimum and the maximum.
resource "aws_eks_node_group" "this" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "${var.name}-workers"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = var.subnet_ids
  instance_types  = [var.node_instance_type]

  scaling_config {
    min_size     = var.node_min_size
    max_size     = var.node_max_size
    desired_size = var.node_min_size
  }

  # Replace workers one at a time during an upgrade, never all at once.
  update_config {
    max_unavailable = 1
  }

  # The autoscaler moves the desired count through the day. Without this,
  # Terraform would call that drift and reset it to the minimum.
  lifecycle {
    ignore_changes = [scaling_config[0].desired_size]
  }

  depends_on = [aws_iam_role_policy_attachment.node]

  tags = var.tags
}