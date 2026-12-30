data "aws_eks_cluster" "lbc" {
  name = "novastore-cluster"
}

data "aws_iam_openid_connect_provider" "lbc" {
  url = data.aws_eks_cluster.lbc.identity[0].oidc[0].issuer
}

locals {
  lbc_oidc = replace(data.aws_eks_cluster.lbc.identity[0].oidc[0].issuer, "https://", "")
}

resource "aws_iam_role" "lbc_novastore" {
  name = "NovaStoreLBControllerRole"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = data.aws_iam_openid_connect_provider.lbc.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.lbc_oidc}:sub" = "system:serviceaccount:kube-system:aws-load-balancer-controller"
          "${local.lbc_oidc}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

resource "aws_iam_policy" "lbc_novastore" {
  name   = "NovaStoreLBControllerPolicy"
  policy = file("${path.module}/lbc-iam-policy.json")
}

resource "aws_iam_role_policy_attachment" "lbc_novastore" {
  role       = aws_iam_role.lbc_novastore.name
  policy_arn = aws_iam_policy.lbc_novastore.arn
}

import {
  to = aws_iam_role.lbc_novastore
  id = "NovaStoreLBControllerRole"
}

import {
  to = aws_iam_policy.lbc_novastore
  id = "arn:aws:iam::701837200870:policy/NovaStoreLBControllerPolicy"
}

import {
  to = aws_iam_role_policy_attachment.lbc_novastore
  id = "NovaStoreLBControllerRole/arn:aws:iam::701837200870:policy/NovaStoreLBControllerPolicy"
}
