#!/usr/bin/env bash
# Live end-to-end test on QDay Aevum testnet (chain 44005).
# Creates two real invoices and pays both: #0 directly, #1 via an
# authorized agent with a spend cap. All keys stay in mode-600 files
# under deploy/ and are NEVER printed. Testnet tokens only, no value.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.foundry/bin:$PATH"

RPC="https://rpc-test.qday.info"
C="0x3364c82dE7934b5014B9f4aDB43B1EB204198d3C"
TUSD8="0x456569838f1d43009A91ebA4263147Afd7233483"
DEPLOYER=$(grep -i "address" deploy/deployer.txt | grep -o "0x[a-fA-F0-9]*" | head -1)
PRIVKEY=$(grep -i "private key" deploy/deployer.txt | grep -o "0x[a-fA-F0-9]*" | head -1)

# Fresh merchant (payee) + agent wallets. Only their addresses are printed.
[ -f deploy/merchant.txt ] || { cast wallet new > deploy/merchant.txt 2>&1; chmod 600 deploy/merchant.txt; }
[ -f deploy/agent.txt ] || { cast wallet new > deploy/agent.txt 2>&1; chmod 600 deploy/agent.txt; }
MERCHANT=$(grep -i "address" deploy/merchant.txt | grep -o "0x[a-fA-F0-9]*" | head -1)
AGENT=$(grep -i "address" deploy/agent.txt | grep -o "0x[a-fA-F0-9]*" | head -1)
AGENTKEY=$(grep -i "private key" deploy/agent.txt | grep -o "0x[a-fA-F0-9]*" | head -1)
echo "deployer: $DEPLOYER"
echo "merchant:  $MERCHANT"
echo "agent:     $AGENT"

NOW=$(date +%s); DUE=$((NOW + 604800)); EXPIRY=$((NOW + 86400))
send() { # $1 = description; rest = cast send args (key appended by caller)
  echo "--- $1"
  shift
  cast send "$@" --rpc-url "$RPC" --legacy --gas-price 1000000000 2>&1 | grep -E "transactionHash|status|blockNumber" || true
}

# Agent needs gas for its own pay tx: 0.05 tQDAY from the deployer.
send "fund agent gas (0.05 tQDAY)" "$AGENT" --value 50000000000000000 --private-key "$PRIVKEY"

# Invoice #0: 1 tUSD8, paid directly by the payer.
send "create invoice #0 (1 tUSD8, direct)" "$C" "createInvoice(address,address,uint256,string,uint256)" \
  "$DEPLOYER" "$MERCHANT" 1000000 'Demo invoice 1 - direct pay' "$DUE" --private-key "$PRIVKEY"
send "approve 2 tUSD8 for contract" "$TUSD8" "approve(address,uint256)" "$C" 2000000 --private-key "$PRIVKEY"
send "pay invoice #0 directly" "$C" "payInvoice(uint256)" 0 --private-key "$PRIVKEY"

# Invoice #1: 1 tUSD8, paid by the authorized agent (cap exactly 1 tUSD8).
send "create invoice #1 (1 tUSD8, agent)" "$C" "createInvoice(address,address,uint256,string,uint256)" \
  "$DEPLOYER" "$MERCHANT" 1000000 'Demo invoice 2 - agent pay' "$DUE" --private-key "$PRIVKEY"
send "authorize agent cap 1 tUSD8, 24h" "$C" "authorizeAgent(address,uint256,uint256)" \
  "$AGENT" 1000000 "$EXPIRY" --private-key "$PRIVKEY"
send "agent pays invoice #1" "$C" "payInvoiceAsAgent(uint256)" 1 --private-key "$AGENTKEY"

echo "=== verification ==="
bal() { cast call "$TUSD8" "balanceOf(address) returns (uint256)" "$1" --rpc-url "$RPC"; }
echo "merchant tUSD8 (expect 2000000 = 2.00): $(bal "$MERCHANT")"
echo "deployer tUSD8 (expect 3000000 = 3.00): $(bal "$DEPLOYER")"
echo "invoice #0: $(cast call "$C" "invoices(uint256) returns (address,address,uint256,string,uint256,uint8,uint256)" 0 --rpc-url "$RPC")"
echo "invoice #1: $(cast call "$C" "invoices(uint256) returns (address,address,uint256,string,uint256,uint8,uint256)" 1 --rpc-url "$RPC")"
echo "agent spent (expect 1000000): $(cast call "$C" "agentRemaining(address,address) returns (uint256)" "$DEPLOYER" "$AGENT" --rpc-url "$RPC")"
echo "explorer: https://explorer-test.qday.info/address/$C"
