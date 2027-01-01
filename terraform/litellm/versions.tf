terraform {
  required_version = ">= 1.11.0"

  required_providers {
    litellm = {
      source  = "BerriAI/litellm"
      version = "1.116.0"
    }
  }
}
