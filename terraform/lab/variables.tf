# Inputs to this configuration.
#
# A variable is a dial somebody outside turns. There is only one, because
# nothing else here changes per machine or per environment yet. Turning every
# repeated value into a variable produces a configuration full of dials
# nobody will ever touch.

variable "kubeconfig_path" {
  description = "Path to the kubeconfig that reaches the lab cluster. Differs per machine, which is what makes it an input rather than a local."
  type        = string
  default     = "~/.kube/config"
}