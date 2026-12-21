terraform {
  required_version = ">= 1.10.0"

  backend "s3" {
    bucket               = "tf-state-911453050078"
    key                  = "waf/examples/regression.tfstate"
    workspace_key_prefix = "terraform-aws-waf"
    use_lockfile         = true
    region               = "eu-central-1"
  }
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
  alias  = "us"
}

module "googlebot_ips" {
  source = "../../../modules/ip_list_fetcher"

  url      = "https://developers.google.com/static/crawling/ipranges/common-crawlers.json"
  root_key = "prefixes"
  ipv4_key = "ipv4Prefix"
  ipv6_key = "ipv6Prefix"
}

locals {
  name_prefix = "waf-ex-${substr(sha1(terraform.workspace), 0, 8)}"

  ip_whitelisting = {
    "tx_group" = {
      ip_address_version = "IPV4"
      ips = [
        "120.0.0.0/32",
      ]
      priority      = 11
      insert_header = { "foo" = "bar" }
    }
    "tx_group_2" = {
      ip_address_version = "IPV4"
      ips = [
        "120.0.1.0/32",
      ]
      priority = 12
      insert_header = {
        "foo"           = "bar"
        "second_header" = "some_value"
      }
    }
    "tx_group_3" = {
      ip_address_version = "IPV4"
      ips = [
        "120.0.2.0/32",
      ]
      priority = 13
    }
    "tx_group_4" = {
      ip_address_version = "IPV6"
      ips = [
        "2001:db8::/32",
      ]
      priority = 14
    }
    "googlebot_ipv4" = {
      ip_address_version = "IPV4"
      ips                = module.googlebot_ips.ipv4_addresses
      priority           = 15
      insert_header      = { "foo" = "bar" }
    }
    "googlebot_ipv6" = {
      ip_address_version = "IPV6"
      ips                = module.googlebot_ips.ipv6_addresses
      priority           = 16
      insert_header      = { "foo" = "bar" }
    }
  }
}

module "waf" {
  source = "../../../"
  providers = {
    aws = aws.us
  }
  waf_name        = local.name_prefix
  waf_scope       = "CLOUDFRONT"
  ip_whitelisting = local.ip_whitelisting
  ip_blocking = {
    "scanners" = {
      ip_address_version = "IPV4"
      ips                = ["192.0.2.10/32"]
      priority           = 5
    }
  }
  blocked_headers = {
    priority = 0
    rules = [
      {
        header            = "host"
        value             = ".cloudfront.net"
        string_match_type = "ENDS_WITH"
      },
    ]
  }
  header_presence_rules = [
    {
      name     = "premium_access"
      priority = 46
      headers  = ["X-Premium-Access"]
      action   = "count"
    },
    {
      name              = "premium_access_content"
      priority          = 47
      headers           = ["X-Premium-Access", "X-Other-Access"]
      action            = "block"
      oversize_handling = "MATCH"
      uri_path          = { search_string = "/content/" }
    }
  ]
  whitelisted_headers = {
    headers = {
      "MyCustomHeader"  = "Lighthouse"
      "MyCustomHeader2" = "Playwright-secretStr1ng-disco"
    }
  }
  anti_ddos_managed_rule_group = {
    override_action       = "count"
    sensitivity_to_block  = "LOW"
    challenge_sensitivity = "MEDIUM"
    rule_action_overrides = { ChallengeAllDuringEvent = "count" }
  }
  token_domains              = ["example.com", "example.org"]
  challenge_immunity_seconds = 3600
  aws_managed_rule_groups = [
    {
      name     = "AWSManagedRulesAnonymousIpList"
      priority = 50
    },
    {
      name     = "AWSManagedRulesAmazonIpReputationList"
      priority = 59
    }
  ]
  aws_managed_rule_labels = [
    {
      name     = "aws_managed_rule_low_limit"
      labels   = ["awswaf:managed:aws:anonymous-ip-list:AnonymousIPList", "awswaf:managed:aws:amazon-ip-list:AWSManagedIPReputationList", "awswaf:managed:aws:amazon-ip-list:AWSManagedReconnaissanceList", "awswaf:managed:aws:amazon-ip-list:AWSManagedIPDDoSList"]
      priority = 60
    },
    {
      name     = "aws_managed_rule_high_limit"
      labels   = ["awswaf:managed:aws:anonymous-ip-list:HostingProviderIPList"]
      limit    = 750
      priority = 61
    }
  ]
  count_requests_from_ch = { enabled = false }
  country_rates = [
    {
      name          = "Group_1-CH"
      limit         = 50000
      country_codes = ["CH"]
      action        = "captcha"
      priority      = 70
    },
    {
      name          = "Group_2-DE_AT_FR"
      limit         = 4000
      country_codes = ["AT", "FR", "DE"]
      action        = "count"
      priority      = 71
    },
    {
      name          = "Very_slow"
      limit         = 100
      country_codes = ["AR", "BD", "BR", "KH", "CN", "CO", "EC", "IN", "ID", "MX", "NP", "PK", "RU", "SG", "TR", "UA", "AE", "ZM", "VN"]
      priority      = 72
    }
  ]
  country_count_rules = [
    {
      name          = "count-CH"
      limit         = 4000
      country_codes = ["CH"]
      priority      = 90
    },
    {
      name          = "count-DE"
      limit         = 1000
      country_codes = ["DE"]
      priority      = 91
    }
  ]
  country_aggregate_rules = [
    {
      name          = "aggregate_CN"
      limit         = 5000
      country_codes = ["CN"]
      priority      = 81
    },
    {
      name             = "aggregate_RU_KP"
      limit            = 1000
      country_codes    = ["RU", "KP"]
      priority         = 82
      action           = "captcha"
      immunity_seconds = 600
    }
  ]
  limit_search_requests_by_countries = {
    limit                 = 100
    evaluation_window_sec = 60
    action                = "count"
    country_codes         = ["CH"]
  }
  everybody_else_config = { limit = 0 }
  block_uri_path_string = []
  allow_uri_path_string = [
    {
      name                  = "allow_next_static"
      priority              = 3
      positional_constraint = "STARTS_WITH"
      search_string         = "/_next/static/"
    },
    {
      name                  = "allow_static_assets"
      priority              = 4
      positional_constraint = "STARTS_WITH"
      search_string         = "/static-assets/"
    },
  ]
  block_articles      = []
  block_regex_pattern = {}
}

module "waf_parallel" {
  source = "../../../"
  providers = {
    aws = aws.us
  }

  waf_name  = "${local.name_prefix}-parallel"
  waf_scope = "CLOUDFRONT"

  ip_whitelisting = local.ip_whitelisting
  whitelisted_headers = {
    headers = {
      "MyCustomHeader"  = "Lighthouse"
      "MyCustomHeader2" = "Playwright-secretStr1ng-disco"
    }
  }
  anti_ddos_managed_rule_group = {
    override_action      = "count"
    sensitivity_to_block = "LOW"
  }
  aws_managed_rule_groups = [
    {
      name     = "AWSManagedRulesAnonymousIpList"
      priority = 50
    },
    {
      name     = "AWSManagedRulesAmazonIpReputationList"
      priority = 59
    }
  ]
  aws_managed_rule_labels = [
    {
      name     = "aws_managed_rule_low_limit"
      labels   = ["awswaf:managed:aws:anonymous-ip-list:AnonymousIPList", "awswaf:managed:aws:amazon-ip-list:AWSManagedIPReputationList", "awswaf:managed:aws:amazon-ip-list:AWSManagedReconnaissanceList", "awswaf:managed:aws:amazon-ip-list:AWSManagedIPDDoSList"]
      priority = 60
    },
    {
      name     = "aws_managed_rule_high_limit"
      labels   = ["awswaf:managed:aws:anonymous-ip-list:HostingProviderIPList"]
      limit    = 750
      priority = 61
    }
  ]
  count_requests_from_ch = { enabled = false }
  country_rates = [
    {
      name          = "Group_1-CH"
      limit         = 50000
      country_codes = ["CH"]
      action        = "captcha"
      priority      = 70
    },
    {
      name          = "Group_2-DE_AT_FR"
      limit         = 4000
      country_codes = ["AT", "FR", "DE"]
      priority      = 71
    },
    {
      name          = "Very_slow"
      limit         = 100
      country_codes = ["AR", "BD", "BR", "KH", "CN", "CO", "EC", "IN", "ID", "MX", "NP", "PK", "RU", "SG", "TR", "UA", "AE", "ZM", "VN"]
      priority      = 72
    }
  ]
  country_count_rules = [
    {
      name          = "count-CH"
      limit         = 4000
      country_codes = ["CH"]
      priority      = 90
    },
    {
      name          = "count-DE"
      limit         = 1000
      country_codes = ["DE"]
      priority      = 91
    }
  ]
  everybody_else_config = { limit = 0 }
  limit_search_requests_by_countries = {
    limit         = 100
    country_codes = ["CH"]
  }
  block_uri_path_string = []
  allow_uri_path_string = []
  block_articles        = []
  block_regex_pattern   = {}
}
