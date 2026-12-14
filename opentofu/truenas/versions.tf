terraform {
  required_version = ">= 1.11.0"

  required_providers {
    truenas = {
      source  = "truenas/truenas"
      version = "~> 1.9"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.5"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }
}

# TRUENAS_ENDPOINT and TRUENAS_API_KEY set the address and key. The NAS
# serves TrueNAS's self-signed certificate.
provider "truenas" {
  insecure = true
}
