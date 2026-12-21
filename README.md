# Waf Module

This module provides WAF resources to attach to cloudfront distribution or load balancer

## Core concepts

This module create the AWS WAF Web ACLs and AWS WAF IP sets necessary to protect a Cloudfront or LB.

It's designed to propose the following rules:

| Priority (default) | Rule Name | Notes |
|---|---|---|
| `var.blocked_headers.priority` (0) | block_based_on_headers | |
| `var.whitelist_group_priority` (1) | whitelist_group | Whitelists bots by downloading IP lists on apply based on `var.google_whitelist_config`, `var.parsely_whitelist_config`, `var.k6_whitelist_config`. Also whitelists custom IP lists defined in `var.ip_whitelisting` |
| defined in `var.ip_blocking[*].priority` | blocklist_<key> | Blocks the IPs of each entry in `var.ip_blocking`. See below |
| `var.limit_search_requests_by_countries.priority` (2) | limit_search_requests_by_countries | Rate limits requests to path `/search` by country. Action `block` (default) or `count` |
| defined in `var.allow_uri_path_string[*].priority` | allow_uri_path_string | Whitelists requests by URI path. Matching requests are immediately allowed and skip all higher-priority-value rules. Set the priority low enough to take precedence over the rate-limiting rules you want to bypass |
| defined in `var.block_uri_path_string[*].priority` | block_uri_path_string | |
| defined in `var.block_articles[*].priority` | block_articles | |
| defined in `var.block_regex_pattern[*].priority` | block_regex_pattern | |
| `var.rate_limit_failsafe_priority` (42) | Rate_limit_everything_apart_from_CH | Failsafe switch in case of attack. Change "count" to "block" in the console to rate limit all countries except Switzerland |
| `var.count_requests_from_ch.priority` (43) | count_requests_from_ch | |
| `var.whitelisted_headers.priority` (44) | whitelist_based_on_headers | |
| defined in `var.anti_ddos_managed_rule_group.priority` (default 45) | AWS Anti-DDoS managed rule group | Optional. Detects and mitigates L7 DDoS attacks via `AWSManagedRulesAntiDDoSRuleSet`. Starts in count mode; set `override_action = "none"` to block and challenge. AWS recommends evaluating it right after the Allow rules and before every other rule. Use `rule_action_overrides` to change the action of a single rule (e.g. `{ ChallengeAllDuringEvent = "count" }` to challenge only suspicious requests during an event). Refer to the [AWS docs](https://docs.aws.amazon.com/waf/latest/developerguide/aws-managed-rule-groups-anti-ddos.html). |
| defined in `var.header_presence_rules[*].priority` | header_presence_rules | Match requests that carry any of the listed headers (any value, empty included), optionally on a URI path. Action `count` (default), `block`, `captcha` or `challenge`. See below |
| defined in `var.aws_managed_rule_groups[*].priority` | AWS Managed rule groups | Each group counts and labels requests; labels can then be acted on by the aws_managed_rule_labels rule. Refer to the [AWS docs](https://docs.aws.amazon.com/waf/latest/developerguide/aws-managed-rule-groups-list.html). Not applicable for `waf_scope = REGIONAL` |
| `var.aws_managed_rule_labels_priority` (60) | AWS managed rule labels rate limit | For each label a configurable action can be applied: block, captcha, or challenge — with optional rate limiting |
| defined in `var.country_rates[*].priority` | country_rates | Geographical rate limit rules, deployed as chunked rule groups (see below) |
| `var.everybody_else_config.priority` (80) | everybody_else_config | Rate limit for all country codes not covered by `country_rates`. Action `block` (default) or `count`. Set `limit = 0` to disable |
| defined in `var.country_aggregate_rules[*].priority` | country_aggregate_rules | Rate limit on the combined traffic of a group of countries (all IPs counted together). Action `count` (default), `challenge`, `captcha` or `block`. See below |
| `var.country_count_rules_priority` (90) | country_count_rules | Rule group that counts requests from specific countries |

## Challenge tokens

Challenges (the Anti-DDoS silent challenge and `challenge` rule actions) set an `aws-waf-token` cookie that is only valid for the host that issued it. When one web ACL protects several sites, set `var.token_domains` to the apex domains so a token is accepted across their subdomains, and `var.challenge_immunity_seconds` to control how long a solved challenge stays valid (AWS default: 300 seconds).

Rate-based rules accept an `evaluation_window_sec` (60, 120, 300 or 600, default 300). Shorter windows react faster to floods.

## IP blocking

Each entry in `var.ip_blocking` creates an IP set named `<waf_name>_blocklist_<key>` and one block rule with the same name in the Web ACL, at the entry's `priority`.

```hcl
ip_blocking = {
  scanners = {
    ip_address_version = "IPV4"
    ips                = ["192.0.2.10/32"]
    priority           = 5
  }
}
```

- The priority decides who wins against the whitelist. With a value above `var.whitelist_group_priority` (default 1), a whitelisted IP is allowed before the block rule sees it. With a value below it, the IP is blocked even when it is whitelisted. Priority 0 is the default of `blocked_headers`, so when both are used, raise `whitelist_group_priority` to make room.
- An IP set holds one address version, so IPv4 and IPv6 addresses need separate entries.
- With `waf_scope = "REGIONAL"` the rule matches any address in `X-Forwarded-For` (see "REGIONAL waf notes"). A request without that header is not evaluated by the rule, and a malformed header does not match.

## Country aggregate rules

`country_rates` and `everybody_else_config` count requests per IP, so a crawler spread over many IPs can stay under the limit with every single IP. `var.country_aggregate_rules` counts all requests from a group of countries together (aggregate key `CONSTANT`). While the combined rate is above `limit` in the evaluation window, the action applies to every request from those countries, including legitimate users.

Each entry becomes one rule placed directly in the Web ACL at its `priority`. Countries listed here stay subject to `everybody_else_config` (they are not added to its exclusion list). Start with `action = "count"` and read the rule's CloudWatch metrics before switching to `challenge`, `captcha` or `block`. With `captcha`, `immunity_seconds` (default 300) sets how long a solved puzzle stays valid; `challenge` uses the Web ACL wide `var.challenge_immunity_seconds`. AWS WAF serves both only to `GET` requests that accept `text/html`; other requests without a valid token are blocked.

```hcl
country_aggregate_rules = [
  {
    name          = "aggregate_CN"
    limit         = 5000
    country_codes = ["CN"]
    priority      = 81
    action        = "count"
  }
]
```

## Header presence rules

Each entry in `var.header_presence_rules` becomes one rule in the Web ACL at its `priority`. The rule matches when the request carries any of the entry's `headers` and, if `uri_path` is set, the URI path matches too.

Headers are matched on the name (case-insensitive), not on the value. Header names may contain letters, digits, `-` and `_`.

| Request | `uri_path` not set | `uri_path = { search_string = "/content/" }` |
|---|---|---|
| Header missing | no match | no match |
| Header present, empty value | match | match if the path contains `/content/` |
| Header present, any value | match | match if the path contains `/content/` |

- `uri_path.positional_constraint` defaults to `CONTAINS` (`EXACTLY`, `STARTS_WITH`, `ENDS_WITH`, `CONTAINS_WORD` also possible). The path is URL-decoded and lowercased before the compare, so `/Cont%65nt/` matches `/content/`.
- `oversize_handling` decides the header check when the request headers are too large for WAF to inspect (over 8 KB or over 200 headers). `NO_MATCH` (default): the rule does not match, so with `action = "block"` a client can avoid the rule by sending oversized headers. `MATCH`: the header check matches, so every oversized request (on `uri_path`, if set) gets the action, with or without the header. Use `MATCH` with `block` and scope it with `uri_path` to limit it to the protected paths.
- Action `count` (default), `block`, `captcha` (with `immunity_seconds`, default 300) or `challenge`. `captcha` and `challenge` are served only to `GET` requests that accept `text/html`; other requests without a valid token are blocked.
- Requests allowed or blocked by a rule with a lower priority value (e.g. the IP whitelist) are not evaluated by this rule.
- Each rule adds the label `name`, fully qualified as `awswaf:<account_id>:webacl:<waf_name>:<name>`. Use it in a WAF logging filter (`label_name_condition`) to log only the requests matched by the rule.

## Country rates — chunked rule groups

The `country_rates` rules are deployed inside WAF rule groups rather than directly in the Web ACL. Because each WAF rule group has a fixed capacity, the module automatically splits `var.country_rates` into chunks of 4 and creates one rule group per chunk (`country_rate_rules_0`, `country_rate_rules_1`, …). This allows you to define an unlimited number of country rate rules without hitting WAF capacity limits.

Each entry in `var.country_rates` maps to one rate-based rule inside the appropriate chunk group. The `priority` field is scoped to the rule group (not the Web ACL), so priorities only need to be unique within `var.country_rates` itself.

## Waf logging

This module does not configure logging. It outputs `web_acl_arn`, so you can attach `aws_wafv2_web_acl_logging_configuration` yourself. That gives you every option the resource supports:

* any destination: S3 bucket, CloudWatch Logs group, or Kinesis Data Firehose (for example, for Parquet conversion)
* `logging_filter` to keep or drop records by action or label
* `redacted_fields` to hide headers, the query string, the URI path, or the method

```hcl
resource "aws_wafv2_web_acl_logging_configuration" "waf" {
  resource_arn            = module.waf.web_acl_arn
  log_destination_configs = [aws_s3_bucket.waf_logs.arn] # name must start with aws-waf-logs-

  logging_filter {
    default_behavior = "DROP"

    filter {
      behavior    = "KEEP"
      requirement = "MEETS_ANY"

      condition {
        action_condition {
          action = "BLOCK"
        }
      }
    }
  }
}
```

[examples/logging](examples/logging) is a complete setup:

* a Firehose stream that converts logs to Parquet in S3
* a Glue table with partition projection
* an Athena workgroup with saved queries (`examples/logging/athena_queries`)

`waf_logs_table.sql.tftpl` in that folder is the Athena table for plain JSON logs delivered directly to S3.

### Migrating from 9.x

Versions before 10.0.0 created the logs bucket, the Athena resources, and the logging configuration inside the module. Upgrading without action **destroys the bucket and its logs** (`force_destroy = true`). To keep them, declare the resources in your own configuration and move the state with `moved` blocks:

```hcl
moved {
  from = module.waf.aws_s3_bucket.logs[0]
  to   = aws_s3_bucket.waf_logs
}

moved {
  from = module.waf.aws_wafv2_web_acl_logging_configuration.logs[0]
  to   = aws_wafv2_web_acl_logging_configuration.waf
}
```

Do the same for any other resource you want to keep: `aws_s3_bucket_ownership_controls.logs`, `aws_s3_bucket_acl.logs`, `aws_s3_bucket_lifecycle_configuration.logs`, `aws_athena_workgroup.waf`, `aws_athena_database.waf`, and `aws_athena_named_query.*`. Run `terraform plan` and confirm it shows no destroys before you apply.

## How do you use this module?

Create the following new module block with the desired parameters (in `waf.tf`?)

INFO: for cloudfront the aws provider should be in us-west-1 region.

```HCL
module "waf" {
  source = "tx-pts-dai/waf/aws"
  version = "~> 0.x"
  providers = {
    aws = aws.us
  }
}
```

For a list of all variables please refer to [the terraform-docs](terraform-docs.md) of the module

### Waf scope: CLOUDFRONT or REGIONAL

By setting the variable `waf_scope` to `REGIONAL` (default is `CLOUDFRONT`) this module will create the described web ACL rules regionally, and it will be possible to attach such rules to an ALB or an API Gateway using the `aws_wafv2_web_acl_association`.

```hcl
resource "aws_wafv2_web_acl_association" "example" {
  resource_arn = aws_api_gateway_stage.example.arn
  # (Required) The Amazon Resource Name (ARN) of the resource to associate with the web ACL. This must be an ARN of an
  # Application Load Balancer or an Amazon API Gateway stage.
  web_acl_arn  = aws_wafv2_web_acl.waf.arn
}
```

### REGIONAL waf notes

General considerations for using forwarded IP addresses

Before you use a forwarded IP address, note the following general caveats:

A header can be modified by proxies along the way, and the proxies might handle the header in different ways.
Attackers might alter the contents of the header in an attempt to bypass AWS WAF inspections.
The IP address inside the header can be malformed or invalid.
The header that you specify might not be present at all in a request.
Considerations for using forwarded IP addresses with AWS WAF

The following list describes requirements and caveats for using forwarded IP addresses in AWS WAF:

For any single rule, you can specify one header for the forwarded IP address. The header specification is case insensitive.
For rate-based rule statements, any nested scoping statements do not inherit the forwarded IP configuration. Specify the configuration for each statement that uses a forwarded IP address.
For geo match and rate-based rules, AWS WAF uses the first address in the header. For example, if a header contains “10.1.1.1, 127.0.0.0, 10.10.10.10”, AWS WAF uses “10.1.1.1”.
For IP set match, you indicate whether to match against the first, last, or any address in the header. If you specify any, AWS WAF inspects all addresses in the header for a match, up to 10 addresses. If the header contains more than 10 addresses, AWS WAF inspects the last 10.
Headers that contain multiple addresses must use a comma separator between the addresses. If a request uses a separator other than a comma, AWS WAF considers the IP addresses in the header malformed.
If the IP addresses inside the header are malformed or invalid, AWS WAF designates the web request as matching the rule or not matching, according to the fallback behavior that you specify in the forwarded IP configuration.
If the header that you specify isn’t present in a request, AWS WAF doesn’t apply the rule to the request at all. This means that AWS WAF doesn't apply the rule action and doesn't apply the fallback behavior.
A rule statement that uses a forwarded IP header for the IP address won’t use the IP address that’s reported by the web request origin. ([source](https://docs.aws.amazon.com/waf/latest/developerguide/waf-rule-statement-forwarded-ip-address.html))

## Problems with the Google bots ?

If the google bot jsonecode throws errors it can be disabled by:

* setting `var.google_whitelist_config.enable = false`

If the `data.http.googlebot` structure throws errors the url can be overridden by:

* setting the variable `var.google_whitelist_config.url` to a valid URL

Similar settings exist for `var.parsely_whitelist_config` and `var.k6_whitelist_config` as well.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.3.0 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.14 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 6.14 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [aws_wafv2_ip_set.blocklist](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/wafv2_ip_set) | resource |
| [aws_wafv2_ip_set.whitelist](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/wafv2_ip_set) | resource |
| [aws_wafv2_regex_pattern_set.string](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/wafv2_regex_pattern_set) | resource |
| [aws_wafv2_rule_group.aws_managed_rule_labels](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/wafv2_rule_group) | resource |
| [aws_wafv2_rule_group.country_count_rules](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/wafv2_rule_group) | resource |
| [aws_wafv2_rule_group.country_rate_rules](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/wafv2_rule_group) | resource |
| [aws_wafv2_rule_group.whitelist](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/wafv2_rule_group) | resource |
| [aws_wafv2_web_acl.waf](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/wafv2_web_acl) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_allow_uri_path_string"></a> [allow\_uri\_path\_string](#input\_allow\_uri\_path\_string) | Allow (whitelist) requests whose URI path matches the given string, defining the positional constraint of the string. Matching requests are immediately allowed and skip all rules with a higher priority value. Set the priority low enough to take precedence over the rate-limiting rules you want to bypass. | <pre>list(object({<br/>    name                  = string<br/>    priority              = number<br/>    positional_constraint = optional(string, "EXACTLY")<br/>    search_string         = string<br/>  }))</pre> | `[]` | no |
| <a name="input_anti_ddos_managed_rule_group"></a> [anti\_ddos\_managed\_rule\_group](#input\_anti\_ddos\_managed\_rule\_group) | Deploy the AWSManagedRulesAntiDDoSRuleSet managed rule group (https://docs.aws.amazon.com/waf/latest/developerguide/aws-managed-rule-groups-anti-ddos.html). Set to null to disable. With override\_action = "count" the group only counts and labels requests; set it to "none" to let the group block and challenge. rule\_action\_overrides maps a rule of the group to an action, e.g. { ChallengeAllDuringEvent = "count" } so that only requests at or above challenge\_sensitivity are challenged during an event. | <pre>object({<br/>    priority                       = optional(number, 45)<br/>    override_action                = optional(string, "count")<br/>    sensitivity_to_block           = optional(string, "LOW")<br/>    challenge_usage                = optional(string, "ENABLED")<br/>    challenge_sensitivity          = optional(string, "HIGH")<br/>    rule_action_overrides          = optional(map(string), {})<br/>    exempt_uri_regular_expressions = optional(list(string), ["\\/api\\/", "(?i)\\.(aac|avi|avif|css|gif|ico|jpe?g|js|json|m3u8|map|mjs|mp[34]|ogg|otf|pdf|png|rss|svg|tiff?|ts|ttf|txt|webm|webp|woff2?|xml)$"])<br/>  })</pre> | `null` | no |
| <a name="input_aws_managed_rule_groups"></a> [aws\_managed\_rule\_groups](#input\_aws\_managed\_rule\_groups) | AWS Managed Rule Groups counting and labeling requests. The labels applied by these groups can be specified in aws\_managed\_rule\_labels to rate limit requests. Available groups are described here https://docs.aws.amazon.com/waf/latest/developerguide/aws-managed-rule-groups-list.html. Not applicable for var.waf\_scope = REGIONAL | <pre>list(object({<br/>    name     = string<br/>    priority = number<br/>  }))</pre> | <pre>[<br/>  {<br/>    "name": "AWSManagedRulesAnonymousIpList",<br/>    "priority": 50<br/>  },<br/>  {<br/>    "name": "AWSManagedRulesAmazonIpReputationList",<br/>    "priority": 51<br/>  }<br/>]</pre> | no |
| <a name="input_aws_managed_rule_labels"></a> [aws\_managed\_rule\_labels](#input\_aws\_managed\_rule\_labels) | AWS Managed rules labels to rate limit. The group using this label must be specified in aws\_managed\_rule\_groups in order to apply the label to incoming requests. Not applicable for var.waf\_scope = REGIONAL | <pre>list(object({<br/>    name                 = string<br/>    labels               = list(string)<br/>    enable_rate_limiting = optional(bool, true)      # if false all requests will be directly blocked<br/>    limit                = optional(number, 500)     # only used if enable_rate_limiting = true<br/>    action               = optional(string, "block") # possible actions: count, block, captcha, challenge<br/>    immunity_seconds     = optional(number, 300)     # only used if action is captcha. Challenge immunity is set web ACL wide with var.challenge_immunity_seconds<br/>    priority             = number<br/>  }))</pre> | <pre>[<br/>  {<br/>    "labels": [<br/>      "awswaf:managed:aws:anonymous-ip-list:AnonymousIPList",<br/>      "awswaf:managed:aws:amazon-ip-list:AWSManagedIPReputationList",<br/>      "awswaf:managed:aws:amazon-ip-list:AWSManagedReconnaissanceList",<br/>      "awswaf:managed:aws:amazon-ip-list:AWSManagedIPDDoSList"<br/>    ],<br/>    "name": "aws_managed_rule_low_limit",<br/>    "priority": 60<br/>  },<br/>  {<br/>    "labels": [<br/>      "awswaf:managed:aws:anonymous-ip-list:HostingProviderIPList"<br/>    ],<br/>    "limit": 750,<br/>    "name": "aws_managed_rule_high_limit",<br/>    "priority": 61<br/>  }<br/>]</pre> | no |
| <a name="input_aws_managed_rule_labels_priority"></a> [aws\_managed\_rule\_labels\_priority](#input\_aws\_managed\_rule\_labels\_priority) | Priority of the aws\_managed\_rule\_labels rule group rule in the WAF ACL. Must not conflict with any other rule priority. | `number` | `60` | no |
| <a name="input_block_articles"></a> [block\_articles](#input\_block\_articles) | The list of articles to block from some country\_codes | <pre>list(object({<br/>    name          = string<br/>    priority      = number<br/>    articles      = set(string)<br/>    country_codes = set(string)<br/>  }))</pre> | `[]` | no |
| <a name="input_block_regex_pattern"></a> [block\_regex\_pattern](#input\_block\_regex\_pattern) | Regex to block articles coming from a list of country\_codes | <pre>map(object({<br/>    description   = string<br/>    priority      = number<br/>    country_codes = set(string)<br/>    regex_string  = string<br/>  }))</pre> | `{}` | no |
| <a name="input_block_uri_path_string"></a> [block\_uri\_path\_string](#input\_block\_uri\_path\_string) | Allow to block specific strings, defining the positional constraint of the string. | <pre>list(object({<br/>    name                  = string<br/>    priority              = number<br/>    positional_constraint = optional(string, "EXACTLY")<br/>    search_string         = string<br/>  }))</pre> | `[]` | no |
| <a name="input_blocked_headers"></a> [blocked\_headers](#input\_blocked\_headers) | Headers to block on. Set to null to disable. 'rules' is a list of header/value match conditions; 'priority' sets the WAF ACL rule priority. | <pre>object({<br/>    priority = optional(number, 0)<br/>    rules = list(object({<br/>      header            = string<br/>      value             = string<br/>      string_match_type = optional(string, "EXACTLY") # possible values: EXACTLY, STARTS_WITH, ENDS_WITH, CONTAINS, CONTAINS_WORD<br/>    }))<br/>  })</pre> | `null` | no |
| <a name="input_challenge_immunity_seconds"></a> [challenge\_immunity\_seconds](#input\_challenge\_immunity\_seconds) | Web ACL wide immunity time, in seconds, of a solved challenge (silent challenge of the Anti-DDoS group and challenge rule actions). Null keeps the AWS default of 300. | `number` | `null` | no |
| <a name="input_count_requests_from_ch"></a> [count\_requests\_from\_ch](#input\_count\_requests\_from\_ch) | If enabled, deploys a rule that counts requests from Switzerland. | <pre>object({<br/>    enabled  = optional(bool, false)<br/>    priority = optional(number, 43)<br/>  })</pre> | `{}` | no |
| <a name="input_country_aggregate_rules"></a> [country\_aggregate\_rules](#input\_country\_aggregate\_rules) | Rate-based rules that count all requests from a group of countries together (aggregate key CONSTANT) instead of per IP. While the combined rate is above the limit, the action applies to every request from those countries. Each rule is placed directly in the web ACL at its priority. Countries listed here are not excluded from everybody\_else\_config. | <pre>list(object({<br/>    name                  = string<br/>    limit                 = number<br/>    priority              = number<br/>    country_codes         = set(string)<br/>    action                = optional(string, "count") # count, challenge, captcha or block<br/>    immunity_seconds      = optional(number, 300)     # only used if action is captcha. Challenge immunity is set web ACL wide with var.challenge_immunity_seconds<br/>    evaluation_window_sec = optional(number, 300)<br/>  }))</pre> | `[]` | no |
| <a name="input_country_count_rules"></a> [country\_count\_rules](#input\_country\_count\_rules) | Enable the deployment of rules that count the requests from specific countries. The priority defined here is the one internal to the rule group. | <pre>list(object({<br/>    name          = string<br/>    limit         = number<br/>    priority      = number<br/>    country_codes = set(string)<br/>  }))</pre> | `[]` | no |
| <a name="input_country_count_rules_priority"></a> [country\_count\_rules\_priority](#input\_country\_count\_rules\_priority) | Priority of the country\_count\_rules rule group rule in the WAF ACL. Must not conflict with any other rule priority. | `number` | `90` | no |
| <a name="input_country_rates"></a> [country\_rates](#input\_country\_rates) | List of limits for groups of countries. | <pre>list(object({<br/>    name                  = string<br/>    limit                 = number<br/>    priority              = number<br/>    action                = optional(string, "block") # possible actions: block, captcha, challenge, count<br/>    immunity_seconds      = optional(number, 300)     # only used if action is captcha. Challenge immunity is set web ACL wide with var.challenge_immunity_seconds<br/>    evaluation_window_sec = optional(number, 300)<br/>    country_codes         = set(string)<br/>  }))</pre> | `[]` | no |
| <a name="input_everybody_else_config"></a> [everybody\_else\_config](#input\_everybody\_else\_config) | Priority and limit for all country\_codes not covered by country\_rates. Set limit to 0 to disable the rule. | <pre>object({<br/>    limit                 = optional(number, 0)<br/>    priority              = optional(number, 80)<br/>    evaluation_window_sec = optional(number, 300)<br/>    action                = optional(string, "block") # possible actions: block, count<br/>  })</pre> | `{}` | no |
| <a name="input_header_presence_rules"></a> [header\_presence\_rules](#input\_header\_presence\_rules) | Rules that match requests carrying any of the given headers, whatever the value (empty values included), optionally only on a URI path. See the README section 'Header presence rules'. Each rule applies its action and adds the label 'name' (awswaf:<account\_id>:webacl:<waf\_name>:<name>). | <pre>list(object({<br/>    name              = string<br/>    priority          = number<br/>    headers           = list(string)                 # header names, 1-64 characters, letters, digits, '-' and '_' only. Matched case-insensitively<br/>    action            = optional(string, "count")    # possible actions: count, block, captcha, challenge<br/>    immunity_seconds  = optional(number, 300)        # only used if action is captcha. Challenge immunity is set web ACL wide with var.challenge_immunity_seconds<br/>    oversize_handling = optional(string, "NO_MATCH") # MATCH or NO_MATCH: result when the request headers are too large for WAF to inspect (over 8 KB or 200 headers)<br/>    uri_path = optional(object({                     # null: any path<br/>      search_string         = string<br/>      positional_constraint = optional(string, "CONTAINS") # possible values: EXACTLY, STARTS_WITH, ENDS_WITH, CONTAINS, CONTAINS_WORD<br/>    }))<br/>  }))</pre> | `[]` | no |
| <a name="input_ip_blocking"></a> [ip\_blocking](#input\_ip\_blocking) | Map of IP lists to block. Each entry creates an IP set and one block rule in the Web ACL at its 'priority', which must not conflict with any other rule priority. With a priority value below 'whitelist\_group\_priority' the IPs are blocked even when they are whitelisted; above it the whitelist wins. See the README section 'IP blocking'. | <pre>map(object({<br/>    ips                = list(string)<br/>    ip_address_version = string # possible values: IPV4, IPV6<br/>    priority           = number<br/>  }))</pre> | `{}` | no |
| <a name="input_ip_whitelisting"></a> [ip\_whitelisting](#input\_ip\_whitelisting) | Map of configurations for whitelisting IP lists. Populate this using the ip\_list\_fetcher sub-module or with static CIDRs. Use 'insert\_header' to add custom headers to whitelisted requests (headers are prefixed automatically with `x-amzn-waf-`). | <pre>map(object({<br/>    ips                = list(string)<br/>    ip_address_version = string # possible values: IPV4, IPV6<br/>    priority           = number<br/>    insert_header      = optional(map(string), null)<br/>  }))</pre> | `{}` | no |
| <a name="input_limit_search_requests_by_countries"></a> [limit\_search\_requests\_by\_countries](#input\_limit\_search\_requests\_by\_countries) | Limit requests on the path /search that comes from the specified list of country\_codes. Rule not deployed if list of countries is empty. | <pre>object({<br/>    priority              = optional(number, 2)<br/>    limit                 = optional(number, 100)<br/>    evaluation_window_sec = optional(number, 300)<br/>    action                = optional(string, "block") # possible actions: block, count<br/>    country_codes         = set(string)<br/>  })</pre> | <pre>{<br/>  "country_codes": [],<br/>  "limit": 100<br/>}</pre> | no |
| <a name="input_logo_path"></a> [logo\_path](#input\_logo\_path) | Company logo path (for 429 pages) | `string` | `""` | no |
| <a name="input_rate_limit_failsafe_priority"></a> [rate\_limit\_failsafe\_priority](#input\_rate\_limit\_failsafe\_priority) | Priority of the rate\_limit\_everything\_apart\_from\_CH failsafe rule in the WAF ACL. Must not conflict with any other rule priority. | `number` | `42` | no |
| <a name="input_token_domains"></a> [token\_domains](#input\_token\_domains) | Domains that accept AWS WAF challenge and CAPTCHA tokens issued for this web ACL, so a token obtained on one protected host is valid on the others (https://docs.aws.amazon.com/waf/latest/developerguide/waf-tokens-domains.html). Null keeps the default (only the host that issued the token). | `list(string)` | `null` | no |
| <a name="input_waf_name"></a> [waf\_name](#input\_waf\_name) | The name for WAF | `string` | `"cloudfront-waf"` | no |
| <a name="input_waf_scope"></a> [waf\_scope](#input\_waf\_scope) | The scope of the deployed waf. Available options [CLOUDFRONT,REGIONAL] | `string` | `"CLOUDFRONT"` | no |
| <a name="input_whitelist_group_priority"></a> [whitelist\_group\_priority](#input\_whitelist\_group\_priority) | Priority of the whitelist rule group rule in the WAF ACL. Must not conflict with any other rule priority. | `number` | `1` | no |
| <a name="input_whitelisted_headers"></a> [whitelisted\_headers](#input\_whitelisted\_headers) | Map of header => value to be whitelisted. Set to null to disable the whitelisting | <pre>object({<br/>    priority          = optional(number, 44)<br/>    headers           = map(string)<br/>    string_match_type = optional(string, "EXACTLY") # possible values: EXACTLY, STARTS_WITH, ENDS_WITH, CONTAINS, CONTAINS_WORD<br/>  })</pre> | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_application_integration_url"></a> [application\_integration\_url](#output\_application\_integration\_url) | URL of the AWS WAF JavaScript SDK integration for this web ACL, used by clients to acquire challenge tokens |
| <a name="output_blocklist_ip_set_ids"></a> [blocklist\_ip\_set\_ids](#output\_blocklist\_ip\_set\_ids) | Map of IP set name to ID created for var.ip\_blocking |
| <a name="output_ip_set_ids"></a> [ip\_set\_ids](#output\_ip\_set\_ids) | Map of IP set name to ID created for the WAF |
| <a name="output_web_acl_arn"></a> [web\_acl\_arn](#output\_web\_acl\_arn) | Web ACL arn |
| <a name="output_web_acl_id"></a> [web\_acl\_id](#output\_web\_acl\_id) | WAF arn used with the cloudfront |
<!-- END_TF_DOCS -->

## Authors

Module is maintained by [Alfredo Gottardo](https://github.com/AlfGot), [David Beauvererd](https://github.com/Davidoutz), [Davide Cammarata](https://github.com/DCamma), [Francisco Ferreira](https://github.com/cferrera) [Demetrio Carrara](https://github.com/sgametrio), [Roland Bapst](https://github.com/rbapst-tamedia) and [Samuel Wibrow](https://github.com/swibrow)

## License

Apache 2 Licensed. See [LICENSE](LICENSE) for full details.
