variable "waf_name" {
  default     = "cloudfront-waf"
  description = "The name for WAF"
  type        = string
}

variable "logo_path" {
  default     = ""
  description = "Company logo path (for 429 pages)"
  type        = string
}

variable "waf_scope" {
  default     = "CLOUDFRONT"
  description = "The scope of the deployed waf. Available options [CLOUDFRONT,REGIONAL]"
  type        = string
  validation {
    condition     = contains(["CLOUDFRONT", "REGIONAL"], var.waf_scope)
    error_message = "var.waf_scope can be either CLOUDFRONT or REGIONAL"
  }
}

## Variables for WAF Rules

variable "ip_whitelisting" {
  description = "Map of configurations for whitelisting IP lists. Populate this using the ip_list_fetcher sub-module or with static CIDRs. Use 'insert_header' to add custom headers to whitelisted requests (headers are prefixed automatically with `x-amzn-waf-`)."
  default     = {}
  type = map(object({
    ips                = list(string)
    ip_address_version = string # possible values: IPV4, IPV6
    priority           = number
    insert_header      = optional(map(string), null)
  }))
  validation {
    condition = alltrue(
      [for item in var.ip_whitelisting :
        (
          item.ip_address_version == "IPV4" || item.ip_address_version == "IPV6") && (
          item.ip_address_version == "IPV6" && alltrue([for ip in item.ips : can(regex("^[0-9a-fA-F:]*/\\d{1,3}", ip))]) ||
          item.ip_address_version == "IPV4" && alltrue([for ip in item.ips : can(regex("^\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}/\\d{1,2}", ip))])
      )]
    )
    error_message = "var.ip_whitelisting.ip_address_version must be either IPV4 or IPV6 with mask. Example: ['1.1.1.1/16'] for IPV4 and ['2001:db8::/32'] for IPV6"
  }
}

variable "ip_blocking" {
  description = "Map of IP lists to block. Each entry creates an IP set and one block rule in the Web ACL at its 'priority', which must not conflict with any other rule priority. With a priority value below 'whitelist_group_priority' the IPs are blocked even when they are whitelisted; above it the whitelist wins. See the README section 'IP blocking'."
  default     = {}
  type = map(object({
    ips                = list(string)
    ip_address_version = string # possible values: IPV4, IPV6
    priority           = number
  }))
  validation {
    condition     = alltrue([for item in var.ip_blocking : contains(["IPV4", "IPV6"], item.ip_address_version)])
    error_message = "ip_blocking[*].ip_address_version must be IPV4 or IPV6."
  }
  validation {
    condition = alltrue(flatten([
      for item in var.ip_blocking : [
        for ip in item.ips : can(cidrhost(ip, 0)) && !can(regex("/0+$", ip)) && can(regex(":", ip)) == (item.ip_address_version == "IPV6")
      ]
    ]))
    error_message = "ip_blocking[*].ips must be valid CIDRs of the entry's ip_address_version with a mask of at least 1, e.g. '192.0.2.10/32' for IPV4 and '2001:db8::/32' for IPV6. A mask of 0 would block every request."
  }
}

variable "whitelist_group_priority" {
  description = "Priority of the whitelist rule group rule in the WAF ACL. Must not conflict with any other rule priority."
  type        = number
  default     = 1
}

variable "whitelisted_headers" {
  description = "Map of header => value to be whitelisted. Set to null to disable the whitelisting"
  type = object({
    priority          = optional(number, 44)
    headers           = map(string)
    string_match_type = optional(string, "EXACTLY") # possible values: EXACTLY, STARTS_WITH, ENDS_WITH, CONTAINS, CONTAINS_WORD
  })
  default = null
}

variable "blocked_headers" {
  description = "Headers to block on. Set to null to disable. 'rules' is a list of header/value match conditions; 'priority' sets the WAF ACL rule priority."
  type = object({
    priority = optional(number, 0)
    rules = list(object({
      header            = string
      value             = string
      string_match_type = optional(string, "EXACTLY") # possible values: EXACTLY, STARTS_WITH, ENDS_WITH, CONTAINS, CONTAINS_WORD
    }))
  })
  default = null
}

variable "header_presence_rules" {
  description = "Rules that match requests carrying any of the given headers, whatever the value (empty values included), optionally only on a URI path. See the README section 'Header presence rules'. Each rule applies its action and adds the label 'name' (awswaf:<account_id>:webacl:<waf_name>:<name>)."
  type = list(object({
    name              = string
    priority          = number
    headers           = list(string)                 # header names, 1-64 characters, letters, digits, '-' and '_' only. Matched case-insensitively
    action            = optional(string, "count")    # possible actions: count, block, captcha, challenge
    immunity_seconds  = optional(number, 300)        # only used if action is captcha. Challenge immunity is set web ACL wide with var.challenge_immunity_seconds
    oversize_handling = optional(string, "NO_MATCH") # MATCH or NO_MATCH: result when the request headers are too large for WAF to inspect (over 8 KB or 200 headers)
    uri_path = optional(object({                     # null: any path
      search_string         = string
      positional_constraint = optional(string, "CONTAINS") # possible values: EXACTLY, STARTS_WITH, ENDS_WITH, CONTAINS, CONTAINS_WORD
    }))
  }))
  default = []
  validation {
    condition     = alltrue([for r in var.header_presence_rules : contains(["count", "block", "captcha", "challenge"], r.action)])
    error_message = "header_presence_rules[*].action must be count, block, captcha or challenge."
  }
  validation {
    condition     = alltrue([for r in var.header_presence_rules : length(r.headers) > 0 && alltrue([for h in r.headers : can(regex("^[A-Za-z0-9_-]{1,64}$", h))])])
    error_message = "header_presence_rules[*].headers must contain at least one header, each 1 to 64 characters long with letters, digits, '-' and '_' only."
  }
  validation {
    condition     = alltrue([for r in var.header_presence_rules : can(regex("^[A-Za-z0-9_-]+$", r.name))])
    error_message = "header_presence_rules[*].name is used as WAF label and must contain letters, digits, '-' and '_' only."
  }
  validation {
    condition     = alltrue([for r in var.header_presence_rules : contains(["MATCH", "NO_MATCH"], r.oversize_handling)])
    error_message = "header_presence_rules[*].oversize_handling must be MATCH or NO_MATCH."
  }
  validation {
    condition     = alltrue([for r in var.header_presence_rules : r.uri_path == null || contains(["EXACTLY", "STARTS_WITH", "ENDS_WITH", "CONTAINS", "CONTAINS_WORD"], try(r.uri_path.positional_constraint, ""))])
    error_message = "header_presence_rules[*].uri_path.positional_constraint must be one of: EXACTLY, STARTS_WITH, ENDS_WITH, CONTAINS, CONTAINS_WORD."
  }
}

variable "aws_managed_rule_groups" {
  description = "AWS Managed Rule Groups counting and labeling requests. The labels applied by these groups can be specified in aws_managed_rule_labels to rate limit requests. Available groups are described here https://docs.aws.amazon.com/waf/latest/developerguide/aws-managed-rule-groups-list.html. Not applicable for var.waf_scope = REGIONAL"
  type = list(object({
    name     = string
    priority = number
  }))
  default = [
    {
      name     = "AWSManagedRulesAnonymousIpList" # Full list of labels from this group: https://docs.aws.amazon.com/waf/latest/developerguide/aws-managed-rule-groups-ip-rep.html
      priority = 50
    },
    {
      name     = "AWSManagedRulesAmazonIpReputationList" # Full list of labels from this group: https://docs.aws.amazon.com/waf/latest/developerguide/aws-managed-rule-groups-ip-rep.html
      priority = 51
    }
  ]
}

variable "aws_managed_rule_labels" {
  description = "AWS Managed rules labels to rate limit. The group using this label must be specified in aws_managed_rule_groups in order to apply the label to incoming requests. Not applicable for var.waf_scope = REGIONAL"
  type = list(object({
    name                 = string
    labels               = list(string)
    enable_rate_limiting = optional(bool, true)      # if false all requests will be directly blocked
    limit                = optional(number, 500)     # only used if enable_rate_limiting = true
    action               = optional(string, "block") # possible actions: count, block, captcha, challenge
    immunity_seconds     = optional(number, 300)     # only used if action is captcha. Challenge immunity is set web ACL wide with var.challenge_immunity_seconds
    priority             = number
  }))
  default = [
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
  validation {
    condition     = length(var.aws_managed_rule_labels) <= 4
    error_message = "var.aws_managed_rule_labels can have a max length of 4."
  }
  validation {
    condition     = alltrue([for rule in var.aws_managed_rule_labels : contains(["count", "block", "captcha", "challenge"], rule.action)])
    error_message = "var.aws_managed_rule_labels.action must be either count, block, captcha or challenge"
  }
}

variable "aws_managed_rule_labels_priority" {
  description = "Priority of the aws_managed_rule_labels rule group rule in the WAF ACL. Must not conflict with any other rule priority."
  type        = number
  default     = 60
}

variable "count_requests_from_ch" {
  description = "If enabled, deploys a rule that counts requests from Switzerland."
  type = object({
    enabled  = optional(bool, false)
    priority = optional(number, 43)
  })
  default = {}
}

variable "country_rates" {
  default     = []
  description = "List of limits for groups of countries."
  type = list(object({
    name                  = string
    limit                 = number
    priority              = number
    action                = optional(string, "block") # possible actions: block, captcha, challenge, count
    immunity_seconds      = optional(number, 300)     # only used if action is captcha. Challenge immunity is set web ACL wide with var.challenge_immunity_seconds
    evaluation_window_sec = optional(number, 300)
    country_codes         = set(string)
  }))
  # Example
  # [
  #   { name         = "Group_1-CH"
  #     limit        = 50000
  #     country_codes = ["CH"]
  #     priority     = 30
  #   },
  #   { name         = "Group_2-DE_AT_FR"
  #     limit        = 4000
  #     country_codes = ["AT", "FR", "DE"]
  #     priority     = 31
  #   },
  #   ...
  #   { name         = "Very_slow"
  #     limit        = 100
  #     country_codes = ["AR", "BD", "BR", "KH", "CN", "CO", "EC", "IN", "ID", "MX", "NP", "PK", "RU", "SG", "TR", "UA", "AE", "ZM", "VN"]
  #     action       = "captcha"
  #     priority     = 35
  #   }
  # ]
  validation {
    condition     = alltrue([for r in var.country_rates : contains(["block", "captcha", "challenge", "count"], r.action)])
    error_message = "country_rates[*].action must be one of block, captcha, challenge or count."
  }
  validation {
    condition     = alltrue([for r in var.country_rates : contains([60, 120, 300, 600], r.evaluation_window_sec)])
    error_message = "country_rates[*].evaluation_window_sec must be one of 60, 120, 300 or 600."
  }
}

variable "everybody_else_config" {
  description = "Priority and limit for all country_codes not covered by country_rates. Set limit to 0 to disable the rule."
  type = object({
    limit                 = optional(number, 0)
    priority              = optional(number, 80)
    evaluation_window_sec = optional(number, 300)
    action                = optional(string, "block") # possible actions: block, count
  })
  default = {}
  validation {
    condition     = contains(["block", "count"], var.everybody_else_config.action)
    error_message = "everybody_else_config.action must be block or count."
  }
  validation {
    condition     = contains([60, 120, 300, 600], var.everybody_else_config.evaluation_window_sec)
    error_message = "everybody_else_config.evaluation_window_sec must be one of 60, 120, 300 or 600."
  }
}

variable "rate_limit_failsafe_priority" {
  description = "Priority of the rate_limit_everything_apart_from_CH failsafe rule in the WAF ACL. Must not conflict with any other rule priority."
  type        = number
  default     = 42
}

variable "limit_search_requests_by_countries" {
  default = {
    limit         = 100
    country_codes = []
  }
  description = "Limit requests on the path /search that comes from the specified list of country_codes. Rule not deployed if list of countries is empty."
  type = object({
    priority              = optional(number, 2)
    limit                 = optional(number, 100)
    evaluation_window_sec = optional(number, 300)
    action                = optional(string, "block") # possible actions: block, count
    country_codes         = set(string)
  })
  validation {
    condition     = contains(["block", "count"], var.limit_search_requests_by_countries.action)
    error_message = "limit_search_requests_by_countries.action must be block or count."
  }
  validation {
    condition     = contains([60, 120, 300, 600], var.limit_search_requests_by_countries.evaluation_window_sec)
    error_message = "limit_search_requests_by_countries.evaluation_window_sec must be one of 60, 120, 300 or 600."
  }
}

variable "block_uri_path_string" {
  default     = []
  description = "Allow to block specific strings, defining the positional constraint of the string."
  type = list(object({
    name                  = string
    priority              = number
    positional_constraint = optional(string, "EXACTLY")
    search_string         = string
  }))
  validation {
    condition     = alltrue([for uri in var.block_uri_path_string : contains(["EXACTLY", "STARTS_WITH", "ENDS_WITH", "CONTAINS", "CONTAINS_WORD"], uri.positional_constraint)])
    error_message = "var.block_uri_path_string.positional_constraint must be one of: EXACTLY, STARTS_WITH, ENDS_WITH, CONTAINS, CONTAINS_WORD"
  }
}

variable "allow_uri_path_string" {
  default     = []
  description = "Allow (whitelist) requests whose URI path matches the given string, defining the positional constraint of the string. Matching requests are immediately allowed and skip all rules with a higher priority value. Set the priority low enough to take precedence over the rate-limiting rules you want to bypass."
  type = list(object({
    name                  = string
    priority              = number
    positional_constraint = optional(string, "EXACTLY")
    search_string         = string
  }))
  validation {
    condition     = alltrue([for uri in var.allow_uri_path_string : contains(["EXACTLY", "STARTS_WITH", "ENDS_WITH", "CONTAINS", "CONTAINS_WORD"], uri.positional_constraint)])
    error_message = "var.allow_uri_path_string.positional_constraint must be one of: EXACTLY, STARTS_WITH, ENDS_WITH, CONTAINS, CONTAINS_WORD"
  }
}

variable "block_articles" {
  default     = []
  description = "The list of articles to block from some country_codes"
  type = list(object({
    name          = string
    priority      = number
    articles      = set(string)
    country_codes = set(string)
  }))
  # Example
  # [
  #   {
  #     name = "teci-439_Block_UK_Articles"
  #     articles = [
  #        "/story/21008846",
  #       "/story/11682567",
  #       "/story/10750748",
  #       "/story/20066183",
  #       "/story/29008823",
  #       "/story/17703007",
  #       "-930543720570"
  #     ]
  #     country_codes = ["GB"]
  #     priority     = 90
  #   },
  #   ...
  # ]
}

variable "block_regex_pattern" {
  default     = {}
  description = "Regex to block articles coming from a list of country_codes"
  type = map(object({
    description   = string
    priority      = number
    country_codes = set(string)
    regex_string  = string
  }))
  # Example
  # {
  #   List_of_Article_to_Block_from_USA = {
  #     description  = "List of Article to Block from USA"
  #     priority     = 110
  #     country_codes = ["US"]
  #     regex_string = "\\/content\\/(168154293778|199781524264|295880478843|456984065155|521246040231|548039927522|770770342355|850519746098|857984311223|875532264517|892009682269|961874634370)$"
  #   }
  # }
}

variable "country_count_rules" {
  description = "Enable the deployment of rules that count the requests from specific countries. The priority defined here is the one internal to the rule group."
  default     = []
  type = list(object({
    name          = string
    limit         = number
    priority      = number
    country_codes = set(string)
  }))
  # Example
  # [
  #   { name         = "count-CH"
  #     limit        = 50000
  #     country_codes = ["CH"]
  #     priority     = 90
  #   },
  #   { name         = "count-DE_AT_FR"
  #     limit        = 4000
  #     country_codes = ["AT", "FR", "DE"]
  #     priority     = 91
  #   },
  #   ...
  # ]
}

variable "country_count_rules_priority" {
  description = "Priority of the country_count_rules rule group rule in the WAF ACL. Must not conflict with any other rule priority."
  type        = number
  default     = 90
}

variable "country_aggregate_rules" {
  description = "Rate-based rules that count all requests from a group of countries together (aggregate key CONSTANT) instead of per IP. While the combined rate is above the limit, the action applies to every request from those countries. Each rule is placed directly in the web ACL at its priority. Countries listed here are not excluded from everybody_else_config."
  type = list(object({
    name                  = string
    limit                 = number
    priority              = number
    country_codes         = set(string)
    action                = optional(string, "count") # count, challenge, captcha or block
    immunity_seconds      = optional(number, 300)     # only used if action is captcha. Challenge immunity is set web ACL wide with var.challenge_immunity_seconds
    evaluation_window_sec = optional(number, 300)
  }))
  default = []
  # Example
  # [
  #   { name          = "aggregate_CN"
  #     limit         = 5000
  #     country_codes = ["CN"]
  #     priority      = 81
  #   }
  # ]
  validation {
    condition     = alltrue([for r in var.country_aggregate_rules : contains(["count", "challenge", "captcha", "block"], r.action)])
    error_message = "country_aggregate_rules[*].action must be one of count, challenge, captcha or block."
  }
  validation {
    condition     = alltrue([for r in var.country_aggregate_rules : r.immunity_seconds >= 60 && r.immunity_seconds <= 259200])
    error_message = "country_aggregate_rules[*].immunity_seconds must be between 60 and 259200."
  }
  validation {
    condition     = alltrue([for r in var.country_aggregate_rules : contains([60, 120, 300, 600], r.evaluation_window_sec)])
    error_message = "country_aggregate_rules[*].evaluation_window_sec must be one of 60, 120, 300 or 600."
  }
  validation {
    condition     = alltrue([for r in var.country_aggregate_rules : r.limit >= 10])
    error_message = "country_aggregate_rules[*].limit must be at least 10."
  }
}

variable "anti_ddos_managed_rule_group" {
  description = "Deploy the AWSManagedRulesAntiDDoSRuleSet managed rule group (https://docs.aws.amazon.com/waf/latest/developerguide/aws-managed-rule-groups-anti-ddos.html). Set to null to disable. With override_action = \"count\" the group only counts and labels requests; set it to \"none\" to let the group block and challenge. rule_action_overrides maps a rule of the group to an action, e.g. { ChallengeAllDuringEvent = \"count\" } so that only requests at or above challenge_sensitivity are challenged during an event."
  type = object({
    priority                       = optional(number, 45)
    override_action                = optional(string, "count")
    sensitivity_to_block           = optional(string, "LOW")
    challenge_usage                = optional(string, "ENABLED")
    challenge_sensitivity          = optional(string, "HIGH")
    rule_action_overrides          = optional(map(string), {})
    exempt_uri_regular_expressions = optional(list(string), ["\\/api\\/", "(?i)\\.(aac|avi|avif|css|gif|ico|jpe?g|js|json|m3u8|map|mjs|mp[34]|ogg|otf|pdf|png|rss|svg|tiff?|ts|ttf|txt|webm|webp|woff2?|xml)$"])
  })
  default = null
  validation {
    condition     = var.anti_ddos_managed_rule_group == null || contains(["count", "none"], try(var.anti_ddos_managed_rule_group.override_action, ""))
    error_message = "anti_ddos_managed_rule_group.override_action must be \"count\" or \"none\"."
  }
  validation {
    condition     = var.anti_ddos_managed_rule_group == null || alltrue([for s in [try(var.anti_ddos_managed_rule_group.sensitivity_to_block, ""), try(var.anti_ddos_managed_rule_group.challenge_sensitivity, "")] : contains(["LOW", "MEDIUM", "HIGH"], s)])
    error_message = "anti_ddos_managed_rule_group sensitivities must be LOW, MEDIUM or HIGH."
  }
  validation {
    condition     = var.anti_ddos_managed_rule_group == null || contains(["ENABLED", "DISABLED"], try(var.anti_ddos_managed_rule_group.challenge_usage, ""))
    error_message = "anti_ddos_managed_rule_group.challenge_usage must be ENABLED or DISABLED."
  }
  validation {
    condition = var.anti_ddos_managed_rule_group == null || alltrue([
      for rule, action in try(var.anti_ddos_managed_rule_group.rule_action_overrides, {}) :
      contains(["ChallengeAllDuringEvent", "ChallengeDDoSRequests", "DDoSRequests"], rule) && contains(["allow", "block", "count", "challenge", "captcha"], action)
    ])
    error_message = "anti_ddos_managed_rule_group.rule_action_overrides keys must be ChallengeAllDuringEvent, ChallengeDDoSRequests or DDoSRequests and values one of allow, block, count, challenge, captcha."
  }
  validation {
    condition     = var.anti_ddos_managed_rule_group == null || length(try(var.anti_ddos_managed_rule_group.exempt_uri_regular_expressions, [])) <= 5
    error_message = "anti_ddos_managed_rule_group.exempt_uri_regular_expressions can have a max length of 5."
  }
}

variable "token_domains" {
  description = "Domains that accept AWS WAF challenge and CAPTCHA tokens issued for this web ACL, so a token obtained on one protected host is valid on the others (https://docs.aws.amazon.com/waf/latest/developerguide/waf-tokens-domains.html). Null keeps the default (only the host that issued the token)."
  type        = list(string)
  default     = null
}

variable "challenge_immunity_seconds" {
  description = "Web ACL wide immunity time, in seconds, of a solved challenge (silent challenge of the Anti-DDoS group and challenge rule actions). Null keeps the AWS default of 300."
  type        = number
  default     = null
  validation {
    condition     = var.challenge_immunity_seconds == null || try(var.challenge_immunity_seconds >= 60 && var.challenge_immunity_seconds <= 259200, false)
    error_message = "challenge_immunity_seconds must be between 60 and 259200."
  }
}
