variable "litellm_url" {
  description = "LiteLLM base URL. Local default; the provider talks to the proxy over HTTPS."
  type        = string
  default     = "https://litellm.localhost"
}

variable "litellm_master_key" {
  description = "LiteLLM master key. Supply from the environment at apply time (TF_VAR_litellm_master_key). Never stored in files or state plans."
  type        = string
  sensitive   = true
  ephemeral   = true
}

variable "grafana_token" {
  description = "Grafana service-account token for the mcp-grafana backend. Supplied at apply time; the Secret itself is created out-of-band (make secrets pattern)."
  type        = string
  sensitive   = true
  ephemeral   = true
}

variable "example_user_email" {
  description = "Owner of the example key. Must be a non-admin user."
  type        = string
  default     = "mcp-example@stack.localhost"
}
