#!/usr/bin/env bash
# Runs every test in a real AWS account (us-east-2), then destroys everything.
# Usage: AWS_PROFILE=<sandbox> ./run.sh [test numbers, e.g. 02 08]
set -uo pipefail
cd "$(dirname "$0")"
export AWS_REGION=us-east-2 AWS_PAGER="" TF_IN_AUTOMATION=1 TF_INPUT=0
ROOT=$PWD; FAIL=0
mkdir -p raw-output results
tf(){ terraform -chdir="$ROOT/tests/$T" "$@"; }
say(){ printf '\n### %s\n' "$*"; }
apply(){ say "terraform apply"; tf apply -auto-approve -no-color; echo "[apply exit=$?]"; }
plan(){ say "terraform plan (0 = no changes, 2 = changes, 1 = error)"; tf plan -detailed-exitcode -no-color; echo "[plan exit=$?]"; }
rplan(){ say "terraform plan -refresh-only (0 = no drift, 2 = drift, 1 = error)"; tf plan -refresh-only -detailed-exitcode -no-color; echo "[refresh-only exit=$?]"; }
state(){ say "RULES IN TERRAFORM STATE (aws_security_group.lab)"; tf state show -no-color aws_security_group.lab | grep -E "^\s+(ingress|egress)|from_port|\"[0-9]+\.[0-9]+"; echo "[end state]"; }
rules(){ say "ACTUAL RULES IN AWS"; sleep 5
  aws ec2 describe-security-group-rules --filters "Name=group-id,Values=$SG" \
   --query 'SecurityGroupRules[].[SecurityGroupRuleId,IsEgress,IpProtocol,FromPort,ToPort,CidrIpv4]' --output text
  echo "[end rules]"; }
rogue(){ say "ROGUE: $1 22 from 203.0.113.0/24 via CLI"
  aws ec2 "authorize-security-group-$1" --group-id "$SG" --protocol tcp --port 22 --cidr 203.0.113.0/24 \
   --query Return --output text; sleep 5; }
both(){ rogue ingress; rogue egress; rules; }

t01(){ apply; both; plan; apply; rules; }
t02(){ apply; plan; both; plan; apply; rules; plan; }
t03(){ t02; }
t04(){ apply; say "REVOKE managed ingress rule via CLI"
  id=$(aws ec2 describe-security-group-rules --filters "Name=group-id,Values=$SG" --query 'SecurityGroupRules[?!IsEgress].SecurityGroupRuleId' --output text)
  aws ec2 revoke-security-group-ingress --group-id "$SG" --security-group-rule-ids "$id" --query Return --output text
  rules; plan; apply; rules; plan; apply; rules; plan; }
t05(){ apply; rules; plan; apply; rules; plan; apply; rules; }
t06(){ apply; both; plan; apply; rules; }
t08(){ apply; state; rplan; apply; state; rplan; both; rplan; apply; rules; state; rplan; plan; }
t07(){ apply; rules; say "DESTROY only the exclusive resource"
  tf destroy -target=aws_vpc_security_group_rules_exclusive.lab -auto-approve -no-color; echo "[destroy exit=$?]"; rules; }

# Stable placeholders: the same real ID always maps to the same fake one per file.
sanitize(){ perl -pe 's/\b(sgr|sg|vpc|acl|rtb|dopt)-([0-9a-f]{8,17})\b/"$1-".($m{"$1$2"}\/\/=sprintf("EXAMPLE%02d",++$c{$1}))/ge; s/\b\d{12}\b/123456789012/g'; }

cleanup(){ trap - EXIT INT TERM; echo "== cleanup"
  for d in tests/0[1-8]-* tests/00-base; do T=${d#tests/}
    [ -f "$d/terraform.tfstate" ] || continue
    tf destroy -auto-approve -no-color >"raw-output/destroy-$T.txt" 2>&1 || { echo "DESTROY FAILED: $T"; FAIL=1; }
  done; exit $FAIL; }
trap cleanup EXIT; trap 'FAIL=130; exit 130' INT TERM

export TF_VAR_vpc_id=unused
T=00-base; tf init -no-color >raw-output/init.txt 2>&1 && tf apply -auto-approve -no-color >>raw-output/init.txt 2>&1 || { echo "base failed"; FAIL=1; exit 1; }
TF_VAR_vpc_id=$(tf output -raw vpc_id)
for d in tests/0[1-8]-*; do T=${d#tests/}
  [ $# -eq 0 ] || [[ " $* " == *" ${T%%-*} "* ]] || continue
  echo "== $T"
  tf init -no-color >>raw-output/init.txt 2>&1 || { echo "init failed $T"; FAIL=1; continue; }
  # The SG must exist first so every helper knows its ID.
  tf apply -target=aws_security_group.lab -auto-approve -no-color >"raw-output/setup-$T.txt" 2>&1 || { echo "setup failed $T"; FAIL=1; continue; }
  SG=$(tf output -raw sg_id)
  "t${T%%-*}" >"raw-output/$T.txt" 2>&1
  sanitize <"raw-output/$T.txt" >"results/$T.txt"
  grep -E '^\[(plan|apply|destroy|refresh-only) exit|^### ROGUE' "results/$T.txt"
done
