# Aevum Payables Agent

A stablecoin payment app for humans and AI agents on the Aevum testnet,
built for **Aevum Builder Challenge #1** (DoraHacks, organizer QDay).
Deadline: **11 Dec 2026, 15:00 WIB**. Prizes: $800 / $500 / $200 USDT.
Entry is free; testnet only — nothing here touches mainnet.

**Repo:** <https://github.com/danisefa/aevum-payables-agent>
**Hackathon:** <https://dorahacks.io/hackathon/qday>

## The problem

AI agents already do work for people, but paying for that work is still
awkward: either the human pays every invoice by hand, or the agent gets
the human's wallet and can spend without limits. Both are bad. Humans
need a way to say "this agent may pay my invoices, up to $100, until
Friday" — and nothing more.

## What this is

**PayablesAgent** (`src/PayablesAgent.sol`) is an invoice registry plus
a stablecoin payment rail in one contract:

- **Invoices.** Anyone can create an invoice: payer, payee, amount in
  tUSD8, memo, due date. Status flows `Created → Paid` (exactly once)
  or `Created → Cancelled` (payee only).
- **Direct payment.** The payer calls `payInvoice(id)`. The contract
  pulls tUSD8 from payer to payee with `transferFrom` — the contract
  never holds funds, so there is nothing to steal from it.
- **Scoped agent allowance.** The payer calls
  `authorizeAgent(agent, cap, expiry)`. The agent can then call
  `payInvoiceAsAgent(id)` for that payer's invoices, but only up to
  the cap in total, only before the expiry, and only until the payer
  calls `revokeAgent(agent)`. Least privilege, revocable, on-chain.
- **History.** Every state change emits an event (`InvoiceCreated`,
  `InvoicePaid`, `InvoiceCancelled`, `AgentAuthorized`, `AgentRevoked`).
  The frontend reads history from these events, so every hash shown is
  verifiable on-chain.

## Architecture

```
frontend/            static HTML + JS (ethers v6 via CDN, no build step)
  index.html         wallet connect, invoice list, create/pay, agent panel, history
  app.js             all UI logic; talks to the contract through ethers
  config.js          THE ONLY place with network values (verified, see below)
src/
  PayablesAgent.sol  the contract (original, MIT)
script/
  Deploy.s.sol       Foundry deploy script (forge create mis-parses the
                     constructor address on this toolchain — use the script)
test/
  PayablesAgent.t.sol  27 Foundry tests incl. 2 fuzz tests
  mocks/MockUSD8.sol   test-only ERC-20 standing in for tUSD8
deploy/
  deploy.sh          deploys to Aevum, verifies code on-chain, writes
                     deployment.json + updates config.js (key never printed)
  e2e-test.sh        live end-to-end test: 2 real invoices paid on testnet
  deployment.json    deployed address + explorer link (public)
  *.txt              PRIVATE KEYS (deployer/merchant/agent) — git-ignored
```

Design choices worth knowing:

- **No custody.** Payments are `transferFrom` payer → payee. The
  contract balance stays zero by construction.
- **Cap accounting happens before the token call** in
  `payInvoiceAsAgent`, plus a reentrancy lock, so a malicious token
  cannot double-spend an allowance.
- **Custom errors, not revert strings** — cheaper gas, clearer
  failures, and the frontend can surface the exact reason.
- **Due date is informational.** Paying late is allowed; the date is
  a promise, not an enforcement. (Enforcing it would let a payee
  grief a payer by setting an impossible deadline.)
- **No dependencies in the contract.** The only external interface is
  a 3-function `IERC20` written in the same file, so the contract
  deploys anywhere an ERC-20 exists.

## Workflows

### Human pays an invoice

1. Payee (or anyone) creates an invoice: payer, payee, amount, memo,
   due date.
2. Payer connects a wallet, approves tUSD8 for the contract once,
   clicks **Pay**.
3. `InvoicePaid` is emitted; the frontend shows the tx hash.

### Human delegates to an agent

1. Payer authorizes the agent address with a cap (e.g. 100 tUSD8)
   and an expiry (e.g. 48 hours).
2. The agent pays invoices with `payInvoiceAsAgent`. Each payment
   deducts from the cap.
3. Payer watches `agentRemaining` in the UI and revokes any time.

### Agent's own flow (for the demo video)

1. Agent fetches open invoices for its owner.
2. Agent checks its remaining allowance; skips any invoice over it.
3. Agent pays, logs the tx hash, reports back to the owner.

## Live deployment (Aevum testnet, 2 Dec 2026)

Deployed and tested live — no placeholders left.

| Item | Value |
|---|---|
| Network | QDay Aevum Testnet, chain ID **44005** (`0xABE5`) |
| RPC | `https://rpc-test.qday.info` (HTTPS only, no WebSocket) |
| Explorer | `https://explorer-test.qday.info` |
| Gas token | tQDAY (18 decimals, ~1 gwei) |
| Stablecoin | tUSD8 `0x456569838f1d43009A91ebA4263147Afd7233483` (6 decimals) |
| Faucet | Discord `/faucet` (1 tQDAY + 5 tUSD8) — the web faucet needs mainnet funds, so use Discord |
| Contract | **PayablesAgent `0x3364c82dE7934b5014B9f4aDB43B1EB204198d3C`** |
| Deploy tx | `0xe187ad9a49e52df0ea7ed0c422e03ceaa7ae91cb13b3f628fe880a801dadba91` |
| EVM version | **Shanghai** — Cancun builds deploy then fail with `MCOPY` invalid opcode |
| Explorer verification | not available on Aevum yet — this README + the commit link stand in |

### Live end-to-end test (2 Dec 2026, `deploy/e2e-test.sh`)

Two real invoices, paid on testnet with real tUSD8 from the faucet:

- **Invoice #0 — 1 tUSD8, paid directly** by the payer:
  tx `0xe8d076587b60972d3dfb0bbb8de0997845f45627b770be5047108a5b553c6260`
- **Invoice #1 — 1 tUSD8, paid by an authorized agent** under a 1 tUSD8 /
  24h cap:
  tx `0x6b28b7d3b75b46c07117629cc1bc77796b4476b2540152ca3f69b38fac58a1f6`

After both: merchant holds 2.00 tUSD8, deployer holds 3.00 tUSD8, both
invoices read status `Paid`. (`agentRemaining` reads 0 afterwards —
that is the *remaining* cap after spending the full 1 tUSD8, not the
amount spent.)

## How to run the tests

```bash
# once: install Foundry (https://getfoundry.sh)
curl -L https://foundry.paradigm.xyz | bash
foundryup

# from this directory
forge test
```

The suite covers: invoice creation (fields, events, validation),
direct payment (balances move, status flips, event), double-pay and
non-payer reverts, payment without approval / without balance,
cancellation rules, agent cap enforcement (cumulative, exact-cap,
single-invoice over cap), expiry, revocation, re-authorization
resets spent, and two fuzz tests (arbitrary amounts; cap boundary).

## How to deploy (testnet)

Network values are verified and already in `frontend/config.js`
(chain 44005, RPC `https://rpc-test.qday.info`, tUSD8
`0x456569838f1d43009A91ebA4263147Afd7233483`, 6 decimals).

1. Get testnet funds: in the QDay Discord, run `/faucet <your address>`
   (1 tQDAY + 5 tUSD8). The web faucet needs mainnet funds, so use
   Discord. If you have never used the server, react ✅ in `#verify`
   first.
2. Put your testnet-only private key in `deploy/deployer.txt`
   (`cast wallet new` makes one; never use a mainnet key). The deploy
   script reads it from that file and never prints it.
3. Deploy:
   ```bash
   bash deploy/deploy.sh
   ```
   This runs the Foundry script (`script/Deploy.s.sol`), verifies the
   code exists on-chain, writes `deploy/deployment.json`, and fills
   `frontend/config.js` → `contractAddress` in. (Do not use
   `forge create --constructor-args` here: this toolchain mis-parses
   the address argument.)
4. Run the live end-to-end test:
   ```bash
   bash deploy/e2e-test.sh
   ```
   It creates two real invoices and pays both — directly and via an
   authorized agent — then prints the verification.
5. Open `frontend/index.html` (serve it, e.g. `python3 -m http.server`
   from `frontend/` — do not open it as `file://`, wallet injection
   is unreliable there). Connect a testnet wallet and run the demo flow.
6. Explorer verification is not available on Aevum yet: link this repo
   and the exact commit in the submission instead.

## Submission checklist

- [x] Contract deployed on Aevum testnet, code verified on-chain
- [x] Real tUSD8 payments on testnet (direct + agent, tx hashes above)
- [x] 27 Foundry tests passing (`forge test`)
- [x] Working frontend (`frontend/`, no build step)
- [ ] Demo video (3–5 min, see plan below)
- [x] Public GitHub repo: <https://github.com/danisefa/aevum-payables-agent>
- [ ] Submit at <https://dorahacks.io/hackathon/qday> before
      **11 Dec 2026, 15:00 WIB**

## Demo plan (for the submission video, 1–5 min)

1. **0:00–0:30** — the problem: agents need to pay, humans need limits.
2. **0:30–1:30** — create an invoice in the UI; show it listed.
3. **1:30–2:30** — authorize an agent with a 100 tUSD8 cap; agent
   pays a 60 tUSD8 invoice; show remaining 40 tUSD8.
4. **2:30–3:30** — try to pay a 50 tUSD8 invoice as the agent: it
   reverts (cap exceeded); pay it as the human instead. Then revoke
   the agent and show the agent can no longer pay.
5. **3:30–end** — history view with tx hashes on the explorer;
   close on the safety point: no custody, capped, expiring, revocable.

## Aevum quirks that shaped this build

From the starter kit docs and the QDay wiki, verified live:

- **EVM is Shanghai.** `foundry.toml` sets `evm_version = "shanghai"`;
  a Cancun build deploys and then fails with `MCOPY` invalid opcode.
- **`eth_getLogs` caps at 1,000 blocks per call.** The frontend scans
  history in 1,000-block chunks (`queryFilterChunked` in `app.js`).
- **No WebSocket RPC.** Poll over HTTPS only.
- **Legacy (type 0) transactions** are the safest choice for scripts
  (`--legacy` in the deploy and test scripts).
- **Explorer contract verification is not available yet.** Link the repo
  and the exact commit in the submission instead.
- **QDay's ERC-8004 registry is still in internal testing** and is not
  open for this challenge, so agent identity lives in this contract's
  own allowance mapping, not in a registry.
- **Judging counts activity on Aevum.** Payments that settle only on
  another chain do not count — everything here settles on Aevum.

## Judging criteria — how this maps

- **Agent actions / agentic UX:** the agent pays real invoices
  end-to-end, with its own on-chain identity and auditable history.
- **Safety, trust and controls:** no custody, spend cap, expiry,
  revocation, allowance accounted before the token call, reentrancy
  lock, custom errors.
- **Stablecoin payments:** every payment is a real tUSD8 transfer,
  payer → payee, with events the UI renders as history.
- **Completeness:** contract + tests + working frontend + README +
  demo plan, all in this repo.
