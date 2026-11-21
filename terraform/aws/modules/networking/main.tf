# Ask AWS which zones exist rather than hardcoding names, because zone names
# differ between regions.
data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  # The first az_count zones, for example ["us-west-2a", "us-west-2b"].
  azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)
}

resource "aws_vpc" "this" {
  cidr_block = var.vpc_cidr

  # EKS needs both of these switched on.
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(var.tags, { Name = var.name })
}

# Private: /20 slices 0, 1, 2. Large because every EKS pod takes a real address.
resource "aws_subnet" "private" {
  count = var.az_count

  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 4, count.index)
  availability_zone = local.azs[count.index]

  # Two tag-discovery mechanisms, both read at runtime by software Terraform
  # does not manage. internal-elb is where internal load balancers may go.
  # karpenter.sh/discovery is where Karpenter may launch nodes, and its value
  # must equal the cluster name. This module has no concept of a cluster; it
  # works because the environment passes the same name to both modules, and
  # nothing enforces that. See ADR-0024.
  tags = merge(var.tags, {
    Name                              = "${var.name}-private-${local.azs[count.index]}"
    Tier                              = "private"
    "kubernetes.io/role/internal-elb" = "1"
    "karpenter.sh/discovery"          = var.name
  })
}

# Public: /24 slices from 48, the first free space after the private block.
resource "aws_subnet" "public" {
  count = var.az_count

  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 48 + count.index)
  availability_zone = local.azs[count.index]

  # The load balancer controller finds its subnets by reading this tag. Nothing
  # in Terraform tells it, so removing this breaks load balancer creation and a
  # plan still reports no changes. See ADR-0023.
  tags = merge(var.tags, {
    Name                     = "${var.name}-public-${local.azs[count.index]}"
    Tier                     = "public"
    "kubernetes.io/role/elb" = "1"
  })
}

# Database: /24 slices from 64. Separate so the database can be walled off
# from the application tier by network rule. Deliberately carries neither role
# tag, so no load balancer can ever be placed here.
resource "aws_subnet" "database" {
  count = var.az_count

  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 64 + count.index)
  availability_zone = local.azs[count.index]

  tags = merge(var.tags, { Name = "${var.name}-database-${local.azs[count.index]}", Tier = "database" })
}

# The front door for public subnets. Free.
resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id

  tags = merge(var.tags, { Name = var.name })
}

# A fixed public address for each NAT gateway.
resource "aws_eip" "nat" {
  count = var.nat_gateway_count

  domain = "vpc"

  tags = merge(var.tags, { Name = "${var.name}-nat-${local.azs[count.index]}" })
}

# The one-way door out for private subnets. About 33 USD a month each, plus a
# charge per gigabyte. Lives in a public subnet because it needs the front door.
resource "aws_nat_gateway" "this" {
  count = var.nat_gateway_count

  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id

  tags = merge(var.tags, { Name = "${var.name}-${local.azs[count.index]}" })

  depends_on = [aws_internet_gateway.this]
}

# Public signpost: outside world goes through the internet gateway.
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = merge(var.tags, { Name = "${var.name}-public" })
}

resource "aws_route_table_association" "public" {
  count = var.az_count

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Private signposts: one per zone, each pointing at a NAT gateway.
#
# The % picks which one. With one NAT gateway every zone points at it. With
# one per zone, each zone points at its own, so losing a zone does not cut
# off the others.
resource "aws_route_table" "private" {
  count = var.az_count

  vpc_id = aws_vpc.this.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.this[count.index % var.nat_gateway_count].id
  }

  tags = merge(var.tags, { Name = "${var.name}-private-${local.azs[count.index]}" })
}

resource "aws_route_table_association" "private" {
  count = var.az_count

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}

# Database signpost: no route to the outside world at all. A database never
# needs to start a conversation with the internet.
resource "aws_route_table" "database" {
  vpc_id = aws_vpc.this.id

  tags = merge(var.tags, { Name = "${var.name}-database" })
}

resource "aws_route_table_association" "database" {
  count = var.az_count

  subnet_id      = aws_subnet.database[count.index].id
  route_table_id = aws_route_table.database.id
}