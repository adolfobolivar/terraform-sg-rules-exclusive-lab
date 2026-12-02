# What does `aws_vpc_security_group_rules_exclusive` actually do?

Terraform tests of
[`aws_vpc_security_group_rules_exclusive`](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_rules_exclusive)
against a real AWS account.

**Short answer:** with the standalone `aws_vpc_security_group_ingress_rule` and
`aws_vpc_security_group_egress_rule` resources, a normal `plan` does not show rules
that someone else adds to your security group, and `apply` leaves them in place.
This resource makes those rules show up in `plan`, and `apply` removes them. It does
not block anyone from adding them.

`plan -refresh-only` can report those rules without this resource, but only until
the next `apply` of any kind. After that, Terraform stops reporting them (test 8).

Tested with Terraform 1.17.2 and AWS provider 6.74.0 in us-east-2. Tests 1–7 ran on
2026-11-30 and test 8 on 2026-12-01. Each test ran once.

## How it works

Terraform can manage security group rules in three ways. They differ in what they
ask AWS during `plan`:

| | Standalone rule resource | Standalone rules + exclusive | Inline `ingress`/`egress` blocks |
|---|---|---|---|
| Question asked | "Does *my* rule still exist and match?" | Also: "What are *all* the rule IDs in this group?" | "What are *all* the rules in this group?" |
| Compares | One rule's settings | The full list of rule IDs | The full set of rule contents |
| Normal `plan` shows rules added by others | No | Yes | Yes |
| `apply` removes them | No | Yes | Yes |

**A note on standalone rules.** Even without inline blocks, the `aws_security_group`
resource reads every rule in the group on refresh and stores them in state. A normal
`plan` hides that because it plans no change, but `plan -refresh-only` shows it. The
next `apply` saves those rules into state, so later refresh-only plans report nothing.
See test 8 and [Drift detection with `-refresh-only`](#drift-detection-with--refresh-only).

The exclusive resource does not watch AWS or receive events. It uses Terraform's normal
refresh and comparison, applied to the whole group:

```text
Code lists:              [sgr-01]
Someone adds SSH:        AWS now has sgr-01 and sgr-04

terraform plan
  rule resource:         look up sgr-01 -> exists, matches -> no changes
  exclusive resource:    list all rules -> [sgr-01, sgr-04]
                         code wants        [sgr-01]
                         difference        - sgr-04 -> change detected

terraform apply
  exclusive resource:    revoke sgr-04
```

Between the manual change and the next `apply`, the added rule is live.

**The two resources work together.** The exclusive resource knows only rule IDs, not
ports or CIDRs. It can revoke a rule but cannot create one; the rule resources do that.
Two consequences follow:

- If a managed rule is deleted, its rule resource recreates it with a new ID and the
  exclusive list is updated (test 4).
- If a managed rule's ID is left off the list, the two resources work against each
  other: one creates the rule and the other revokes it (test 5).

An edit that keeps the same rule ID should be caught by the rule resource, not the
exclusive one. We did not test that case.

The tests below show the behavior. The description of what each resource looks up is
based on knowledge of the provider; we did not trace its API calls.

## Results

"Rogue rules" are one ingress and one egress rule (TCP 22, `203.0.113.0/24`, a
documentation-only range) added with the AWS CLI, outside Terraform.

| # | Test | Result | Output |
|---|---|---|---|
| 1 | Standalone rules only, add rogue rules | `plan`: **No changes**. Rogue rules survive `apply`. | [log](results/01-baseline.txt) |
| 2 | Standalone rules + exclusive, add rogue rules | `plan` shows both. `apply` **revokes both**; the next plan is clean. | [log](results/02-exclusive.txt) |
| 3 | Inline `ingress`/`egress` blocks, add rogue rules | Also detected and revoked. | [log](results/03-inline.txt) |
| 4 | Exclusive, delete a managed rule | The rule resource recreates it with a new ID and the exclusive list updates, in **one apply**. | [log](results/04-deleted-rule.txt) |
| 5 | Exclusive, with a Terraform-managed rule left off the list | **The rule is created and revoked in the same apply**, then it flips on and off. | [log](results/05-forgotten-id.txt) |
| 6 | Exclusive with empty lists, add rogue rules | `apply` removes every rule. | [log](results/06-empty-lists.txt) |
| 7 | Destroy only the exclusive resource | Rules **stay**. Only enforcement ends. | [log](results/07-destroy.txt) |
| 8 | Standalone rules only, add rogue rules, use `plan -refresh-only` | Reported (exit 2). After one `apply` with no changes, **no longer reported** (exit 0), though the rules remain in AWS. | [log](results/08-refresh-only.txt) |

## The difference in one plan

Same security group and same rogue rules. Without the resource (test 1):

```text
No changes. Your infrastructure matches the configuration.
```

With it (test 2, abridged):

```text
# aws_vpc_security_group_rules_exclusive.lab will be updated in-place
  ~ egress_rule_ids   = [
      - "sgr-EXAMPLE03",
  ~ ingress_rule_ids  = [
      - "sgr-EXAMPLE04",
Plan: 0 to add, 1 to change, 0 to destroy.
```

The plan names rule IDs only, not ports or CIDRs. Look a rule up before removing it:

```sh
aws ec2 describe-security-group-rules --security-group-rule-ids <sgr-id>
```

## The main trap: forgetting an ID

In test 5, a rule was managed by Terraform but missing from the exclusive list:

| Step | Is the 8443 rule in AWS? | Exit code of the next plan |
|---|---|---|
| Apply 1 (reports success, "4 added") | No | 2 (recreate it) |
| Apply 2 | Yes | 2 (revoke it) |
| Apply 3 | No | not run |

No apply failed. An application relying on that port would work or break depending
on how many times the pipeline had run. Our test forces the rule to be created before
the exclusive resource with `depends_on`; without that, the order is not guaranteed.

To avoid it, build the list from the rules instead of typing IDs by hand. This pattern
was not part of the tests:

```hcl
resource "aws_vpc_security_group_ingress_rule" "this" {
  for_each          = var.ingress
  security_group_id = aws_security_group.this.id
  # ...
}

resource "aws_vpc_security_group_rules_exclusive" "this" {
  security_group_id = aws_security_group.this.id
  ingress_rule_ids  = [for r in aws_vpc_security_group_ingress_rule.this : r.id]
  egress_rule_ids   = [for r in aws_vpc_security_group_egress_rule.this : r.id]
}
```

## Drift detection with `-refresh-only`

Test 8 used standalone rules without the exclusive resource:

| Step | Rogue rules in AWS? | Rogue rules in state? | `plan -refresh-only` exit |
|---|---|---|---|
| Apply, then apply again to settle state | No | No | 0 |
| Add rogue rules with the CLI | Yes | No | **2**: reported |
| `apply` with no changes | Yes | **Yes** | **0**: no longer reported |

The first apply leaves the security group's rule list in state empty, because the rules
are created after the group. On that first run, `-refresh-only` exits 2 because of your
own rules. Test 8 applies twice before adding rogue rules, so the exit 2 comes only from
them.

What this means for a scheduled drift check:
- **It only reports.** `-refresh-only` never revokes a rule.
- **Any apply hides the drift.** If a pipeline applies the workspace for an unrelated
  change before the check runs, the rogue rule is saved into state and the check finds
  nothing. A check that compares the live rules in AWS with the code avoids this.
- **The exclusive resource doesn't have this problem.** It compares AWS with the code,
  not with state, so every normal `plan` shows the rule until it is removed (test 2).

## Conclusions

**Use it when**
- you use standalone rule resources, and
- one Terraform configuration owns every rule in the group, and
- you want manual changes detected and reverted.

**Avoid it when** something else legitimately adds rules to the group, such as another
Terraform state or a Kubernetes controller. Any rule missing from the list is removed,
whoever added it.

**Inline blocks already gave us exclusivity** (test 3). So this resource is mainly
valuable for keeping standalone rules, each with its own ID, while regaining that.

**It is not a preventive control.** A rogue rule stays active until someone runs
`apply`. Use IAM to limit who can change security groups.

**For a scheduled check:**
- **With the exclusive resource:** `plan -detailed-exitcode` exits 2 until the rule is
  removed.
- **Without it:** `plan -detailed-exitcode` misses the rule (test 1), and
  `plan -refresh-only` misses it after any apply (test 8). Compare the rules in AWS
  with your code directly instead.

## Run it yourself

Needs Terraform 1.5+, AWS CLI v2, Bash and Perl. Use a sandbox account. Keep
credentials outside the repo.

```sh
AWS_PROFILE=my-sandbox ./run.sh          # all tests
AWS_PROFILE=my-sandbox ./run.sh 02 08    # only tests 2 and 8
```

It creates a VPC (`10.99.0.0/16`) and security groups in us-east-2, with no instances
or network interfaces. It destroys them when it exits. It is also meant to clean up
after an error or Ctrl-C, but we only checked cleanup after normal runs.
If it prints `DESTROY FAILED`, see `raw-output/`. Everything that supports it is tagged
`Project = sg-rules-exclusive-lab`.

Logs in `results/` have account and resource IDs replaced. `raw-output/` is not
sanitized and is git-ignored.

## Limits

- The security groups were not attached to anything, so no traffic was tested.
- Not tested: IPv6, prefix lists, security-group references, the default security
  group, importing, very large groups, or concurrent applies.
