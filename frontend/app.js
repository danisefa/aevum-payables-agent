/**
 * Aevum Payables Agent — frontend logic (ethers v6, no build step).
 *
 * Flow: connect wallet -> read invoices from the contract -> create an
 * invoice, pay one, or authorize/revoke an agent -> history is read
 * from the contract's own events, so every hash shown is on-chain.
 *
 * Nothing here is deployed or submitted anywhere. All network values
 * come from config.js; if any required value is still a placeholder,
 * the app says so and refuses to send a transaction.
 */

// Minimal ABI: only the functions and events this page uses.
const PAYABLES_ABI = [
  "function createInvoice(address payer, address payee, uint256 amount, string memo, uint256 dueDate) returns (uint256)",
  "function payInvoice(uint256 id)",
  "function payInvoiceAsAgent(uint256 id)",
  "function cancelInvoice(uint256 id)",
  "function getInvoice(uint256 id) view returns (tuple(address payer, address payee, uint256 amount, string memo, uint256 dueDate, uint8 status, uint256 createdAt))",
  "function invoiceCount() view returns (uint256)",
  "function authorizeAgent(address agent, uint256 cap, uint256 expiry)",
  "function revokeAgent(address agent)",
  "function getAgentAllowance(address owner, address agent) view returns (tuple(uint256 cap, uint256 spent, uint256 expiry, bool active))",
  "function agentRemaining(address owner, address agent) view returns (uint256)",
  "event InvoiceCreated(uint256 indexed id, address indexed payer, address indexed payee, uint256 amount, string memo, uint256 dueDate)",
  "event InvoicePaid(uint256 indexed id, address indexed payer, address indexed payee, uint256 amount, address paidBy, bool paidByAgent)",
  "event InvoiceCancelled(uint256 indexed id, address indexed cancelledBy)",
  "event AgentAuthorized(address indexed owner, address indexed agent, uint256 cap, uint256 expiry)",
  "event AgentRevoked(address indexed owner, address indexed agent)",
];

const ERC20_ABI = [
  "function approve(address spender, uint256 amount) returns (bool)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function balanceOf(address account) view returns (uint256)",
  "function symbol() view returns (string)",
];

const STATUS_LABELS = ["Created", "Paid", "Cancelled"];

let provider = null; // ethers BrowserProvider (user wallet)
let readProvider = null; // ethers JsonRpcProvider (config RPC, read-only)
let signer = null;
let account = null;
let payables = null; // contract with signer (writes)
let payablesRead = null; // contract with read provider (reads)
let token = null;

const $ = (id) => document.getElementById(id);
const el = (tag, text) => {
  const n = document.createElement(tag);
  if (text !== undefined) n.textContent = text;
  return n;
};

function setStatus(msg, isError) {
  const s = $("status");
  s.textContent = msg;
  s.style.color = isError ? "#b91c1c" : "#065f46";
}

function configReady() {
  const missing = [];
  if (!CONFIG.chainId) missing.push("chainId");
  if (!CONFIG.rpcUrl) missing.push("rpcUrl");
  if (!CONFIG.tokenAddress) missing.push("tokenAddress (tUSD8)");
  if (!CONFIG.contractAddress) missing.push("contractAddress");
  if (!CONFIG.tokenDecimals) missing.push("tokenDecimals");
  return missing;
}

function fmtAmount(raw) {
  return ethers.formatUnits(raw, CONFIG.tokenDecimals);
}

function explorerTx(hash) {
  if (!CONFIG.explorerUrl) return hash;
  const a = document.createElement("a");
  a.href = CONFIG.explorerUrl.replace(/\/$/, "") + "/tx/" + hash;
  a.target = "_blank";
  a.rel = "noopener";
  a.textContent = hash.slice(0, 10) + "…" + hash.slice(-6);
  return a;
}

async function connectWallet() {
  const missing = configReady();
  if (missing.length) {
    setStatus(
      "Config belum lengkap — masih placeholder: " + missing.join(", ") +
      ". Isi config.js dari Discord starter kit dulu.",
      true
    );
    return;
  }
  if (!window.ethereum) {
    setStatus("Tidak ada wallet terdeteksi. Pasang MetaMask dulu.", true);
    return;
  }
  try {
    provider = new ethers.BrowserProvider(window.ethereum);
    readProvider = new ethers.JsonRpcProvider(CONFIG.rpcUrl);
    await provider.send("eth_requestAccounts", []);
    const network = await provider.getNetwork();
    if (Number(network.chainId) !== CONFIG.chainId) {
      setStatus(
        "Wallet ada di chain " + network.chainId + ", tapi app ini butuh " +
        CONFIG.chainId + " (" + CONFIG.chainName + "). Pindah network dulu.",
        true
      );
      return;
    }
    signer = await provider.getSigner();
    account = await signer.getAddress();
    payables = new ethers.Contract(CONFIG.contractAddress, PAYABLES_ABI, signer);
    payablesRead = new ethers.Contract(
      CONFIG.contractAddress, PAYABLES_ABI, readProvider
    );
    token = new ethers.Contract(CONFIG.tokenAddress, ERC20_ABI, signer);

    $("connectBtn").textContent = "Connected: " + account.slice(0, 6) + "…" + account.slice(-4);
    $("connectBtn").disabled = true;
    setStatus("Terhubung ke " + CONFIG.chainName + ".");
    await refreshAll();
  } catch (err) {
    setStatus("Gagal terhubung: " + (err.reason || err.message), true);
  }
}

async function refreshAll() {
  await refreshBalance();
  await refreshInvoices();
  await refreshAllowance();
  await refreshHistory();
}

async function refreshBalance() {
  const bal = await token.balanceOf(account);
  const sym = await token.symbol().catch(() => "tUSD8");
  $("balance").textContent = fmtAmount(bal) + " " + sym;
}

async function refreshInvoices() {
  const list = $("invoiceList");
  list.innerHTML = "";
  const count = Number(await payablesRead.invoiceCount());
  $("invoiceCount").textContent = count + " invoice";
  if (count === 0) {
    list.appendChild(el("p", "Belum ada invoice. Buat yang pertama di bawah."));
    return;
  }
  // Newest first.
  for (let id = count - 1; id >= 0; id--) {
    const inv = await payablesRead.getInvoice(id);
    const card = el("div");
    card.className = "card";
    card.appendChild(el("h3", "#" + id + " — " + fmtAmount(inv.amount) + " tUSD8"));
    card.appendChild(el("p", "Memo: " + inv.memo));
    card.appendChild(el("p", "Payer: " + inv.payer));
    card.appendChild(el("p", "Payee: " + inv.payee));
    card.appendChild(el("p", "Due: " + new Date(Number(inv.dueDate) * 1000).toLocaleString()));
    card.appendChild(el("p", "Status: " + STATUS_LABELS[Number(inv.status)]));

    const actions = el("div");
    actions.className = "actions";
    if (Number(inv.status) === 0) {
      if (inv.payer.toLowerCase() === account.toLowerCase()) {
        const payBtn = el("button", "Pay");
        payBtn.onclick = () => payInvoice(id);
        actions.appendChild(payBtn);
      }
      if (inv.payee.toLowerCase() === account.toLowerCase()) {
        const cancelBtn = el("button", "Cancel");
        cancelBtn.onclick = () => cancelInvoice(id);
        actions.appendChild(cancelBtn);
      }
      const agentBtn = el("button", "Pay as agent");
      agentBtn.title = "Pays with your agent allowance for this payer, if one exists.";
      agentBtn.onclick = () => payInvoiceAsAgent(id);
      actions.appendChild(agentBtn);
    }
    card.appendChild(actions);
    list.appendChild(card);
  }
}

async function refreshAllowance() {
  const agentAddr = $("agentAddress").value.trim();
  if (!ethers.isAddress(agentAddr)) {
    $("allowanceInfo").textContent = "Masukkan alamat agent untuk melihat allowance.";
    return;
  }
  const a = await payablesRead.getAgentAllowance(account, agentAddr);
  $("allowanceInfo").textContent =
    "Cap: " + fmtAmount(a.cap) + " | Spent: " + fmtAmount(a.spent) +
    " | Remaining: " + fmtAmount(await payablesRead.agentRemaining(account, agentAddr)) +
    " | Expiry: " + new Date(Number(a.expiry) * 1000).toLocaleString() +
    " | Active: " + a.active;
}

async function queryFilterChunked(contract, eventName, from, to) {
  // Aevum's eth_getLogs accepts at most 1,000 blocks per call
  // (starter kit Known gotchas), so scan in 1,000-block windows.
  const out = [];
  for (let start = from; start <= to; start += 1000) {
    const end = Math.min(start + 999, to);
    const chunk = await contract.queryFilter(eventName, start, end);
    out.push(...chunk);
  }
  return out;
}

async function refreshHistory() {
  const list = $("historyList");
  list.innerHTML = "";
  const latest = await readProvider.getBlockNumber();
  const from = Math.max(0, latest - CONFIG.historyLookbackBlocks);
  const paid = await queryFilterChunked(payablesRead, "InvoicePaid", from, latest);
  const created = await queryFilterChunked(payablesRead, "InvoiceCreated", from, latest);
  if (paid.length === 0 && created.length === 0) {
    list.appendChild(el("p", "Belum ada event dalam " + CONFIG.historyLookbackBlocks + " blok terakhir."));
    return;
  }
  const rows = [];
  for (const e of created) {
    rows.push({ block: e.blockNumber, text: "Invoice #" + e.args.id + " dibuat — " + fmtAmount(e.args.amount) + " tUSD8 (" + e.args.memo + ")", hash: e.transactionHash });
  }
  for (const e of paid) {
    rows.push({ block: e.blockNumber, text: "Invoice #" + e.args.id + " dibayar — " + fmtAmount(e.args.amount) + " tUSD8 oleh " + e.args.paidBy + (e.args.paidByAgent ? " (agent)" : ""), hash: e.transactionHash });
  }
  rows.sort((a, b) => b.block - a.block);
  for (const r of rows) {
    const li = el("li", r.text + " — tx ");
    li.appendChild(explorerTx(r.hash));
    list.appendChild(li);
  }
}

async function ensureApproval(amount) {
  const allowed = await token.allowance(account, CONFIG.contractAddress);
  if (allowed >= amount) return;
  setStatus("Meminta approval tUSD8 untuk kontrak…");
  const tx = await token.approve(CONFIG.contractAddress, ethers.MaxUint256);
  await tx.wait();
}

async function createInvoice() {
  try {
    const payer = $("invPayer").value.trim();
    const payee = $("invPayee").value.trim();
    const amount = ethers.parseUnits($("invAmount").value.trim(), CONFIG.tokenDecimals);
    const memo = $("invMemo").value.trim();
    const dueDate = Math.floor(new Date($("invDue").value).getTime() / 1000);
    if (!ethers.isAddress(payer) || !ethers.isAddress(payee)) throw new Error("Alamat payer/payee tidak valid.");
    if (amount <= 0n) throw new Error("Amount harus lebih dari 0.");
    if (!dueDate || dueDate * 1000 <= Date.now()) throw new Error("Due date harus di masa depan.");
    setStatus("Mengirim transaksi createInvoice…");
    const tx = await payables.createInvoice(payer, payee, amount, memo, dueDate);
    setStatus("Menunggu konfirmasi… tx " + tx.hash);
    await tx.wait();
    setStatus("Invoice dibuat. Tx " + tx.hash);
    await refreshAll();
  } catch (err) {
    setStatus("Gagal membuat invoice: " + (err.reason || err.message), true);
  }
}

async function payInvoice(id) {
  try {
    const inv = await payablesRead.getInvoice(id);
    await ensureApproval(inv.amount);
    setStatus("Membayar invoice #" + id + "…");
    const tx = await payables.payInvoice(id);
    await tx.wait();
    setStatus("Invoice #" + id + " lunas. Tx " + tx.hash);
    await refreshAll();
  } catch (err) {
    setStatus("Gagal membayar: " + (err.reason || err.message), true);
  }
}

async function payInvoiceAsAgent(id) {
  try {
    setStatus("Membayar invoice #" + id + " sebagai agent…");
    const tx = await payables.payInvoiceAsAgent(id);
    await tx.wait();
    setStatus("Invoice #" + id + " lunas oleh agent. Tx " + tx.hash);
    await refreshAll();
  } catch (err) {
    setStatus("Gagal membayar sebagai agent: " + (err.reason || err.message), true);
  }
}

async function cancelInvoice(id) {
  try {
    setStatus("Membatalkan invoice #" + id + "…");
    const tx = await payables.cancelInvoice(id);
    await tx.wait();
    setStatus("Invoice #" + id + " dibatalkan. Tx " + tx.hash);
    await refreshAll();
  } catch (err) {
    setStatus("Gagal membatalkan: " + (err.reason || err.message), true);
  }
}

async function authorizeAgent() {
  try {
    const agentAddr = $("agentAddress").value.trim();
    const cap = ethers.parseUnits($("agentCap").value.trim(), CONFIG.tokenDecimals);
    const expiry = Math.floor(new Date($("agentExpiry").value).getTime() / 1000);
    if (!ethers.isAddress(agentAddr)) throw new Error("Alamat agent tidak valid.");
    if (cap <= 0n) throw new Error("Cap harus lebih dari 0.");
    if (!expiry || expiry * 1000 <= Date.now()) throw new Error("Expiry harus di masa depan.");
    setStatus("Mengirim authorizeAgent…");
    const tx = await payables.authorizeAgent(agentAddr, cap, expiry);
    await tx.wait();
    setStatus("Agent diotorisasi. Tx " + tx.hash);
    await refreshAll();
  } catch (err) {
    setStatus("Gagal mengotorisasi agent: " + (err.reason || err.message), true);
  }
}

async function revokeAgent() {
  try {
    const agentAddr = $("agentAddress").value.trim();
    if (!ethers.isAddress(agentAddr)) throw new Error("Alamat agent tidak valid.");
    setStatus("Mencabut otorisasi agent…");
    const tx = await payables.revokeAgent(agentAddr);
    await tx.wait();
    setStatus("Agent dicabut. Tx " + tx.hash);
    await refreshAll();
  } catch (err) {
    setStatus("Gagal mencabut agent: " + (err.reason || err.message), true);
  }
}

document.addEventListener("DOMContentLoaded", () => {
  $("connectBtn").onclick = connectWallet;
  $("createBtn").onclick = createInvoice;
  $("authorizeBtn").onclick = authorizeAgent;
  $("revokeBtn").onclick = revokeAgent;
  $("refreshBtn").onclick = refreshAll;
  $("agentAddress").addEventListener("change", refreshAllowance);
  const missing = configReady();
  if (missing.length) {
    setStatus(
      "Config belum lengkap — masih placeholder: " + missing.join(", ") +
      ". Isi frontend/config.js dari Discord starter kit dulu.",
      true
    );
  }
});
