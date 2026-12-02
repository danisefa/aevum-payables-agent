#!/usr/bin/env bash
# Deploy PayablesAgent to QDay Aevum testnet (chain 44005).
# Reads the deployer key from deploy/deployer.txt (mode 600) — the key is
# NEVER printed. Requires the deployer to hold tQDAY (gas) first: claim via
# Discord /faucet <address> (1 tQDAY + 5 tUSD8) or faucet.qday.info.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.foundry/bin:$PATH"

TUSD8="0x456569838f1d43009A91ebA4263147Afd7233483"
RPC="https://rpc-test.qday.info"
DEPLOYER=$(grep -i "address" deploy/deployer.txt | grep -o "0x[a-fA-F0-9]*" | head -1)
PRIVKEY=$(grep -i "private key" deploy/deployer.txt | grep -o "0x[a-fA-F0-9]*" | head -1)
[ -n "$DEPLOYER" ] && [ -n "$PRIVKEY" ] || { echo "deployer key file incomplete"; exit 1; }

echo "deployer: $DEPLOYER"
BAL=$(cast balance "$DEPLOYER" --rpc-url "$RPC")
echo "tQDAY balance: $BAL wei"
[ "$BAL" != "0" ] || { echo "ERROR: deployer has 0 tQDAY — claim the faucet first (Discord /faucet $DEPLOYER)."; exit 1; }

echo "deploying PayablesAgent(token=$TUSD8) ..."
OUT=$(forge script script/Deploy.s.sol:Deploy \
  --rpc-url "$RPC" --private-key "$PRIVKEY" \
  --broadcast --legacy --gas-price 1000000000 2>&1)
echo "$OUT"
CONTRACT=$(echo "$OUT" | grep -i "PayablesAgent deployed at:" | grep -o "0x[a-fA-F0-9]*" | head -1)
[ -n "$CONTRACT" ] || { echo "ERROR: could not parse deployed address"; exit 1; }

echo "deployed at: $CONTRACT"
CODE=$(cast code "$CONTRACT" --rpc-url "$RPC")
[ "$CODE" != "0x" ] || { echo "ERROR: no code at deployed address"; exit 1; }

python3 - "$CONTRACT" <<'EOF'
import json, re, sys
contract = sys.argv[1]
p = "deploy/deployment.json"
json.dump({"network": "QDay Aevum Testnet", "chainId": 44005,
           "contract": contract,
           "token": "0x456569838f1d43009A91ebA4263147Afd7233483",
           "explorer": f"https://explorer-test.qday.info/address/{contract}"},
          open(p, "w"), indent=2)
s = open("frontend/config.js").read()
s = re.sub(r'contractAddress: *"[^"]*"', f'contractAddress: "{contract}"', s)
open("frontend/config.js", "w").write(s)
print("wrote", p, "and updated frontend/config.js contractAddress")
EOF
echo "explorer: https://explorer-test.qday.info/address/$CONTRACT"
