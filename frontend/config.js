/**
 * Aevum Payables Agent — network and contract configuration.
 *
 * Values verified 2026-12-02 from three agreeing sources: the QDay wiki
 * (wiki.qday.info), qday.io official links, and the starter kit repo
 * itself (packages/aevum/src/chain.ts + contracts.ts, cloned to
 * ~/workspace/aevum-starter-kit), plus a live RPC check (eth_chainId
 * returned 0xabe5 = 44005, and tUSD8 has deployed bytecode).
 * Only contractAddress is still pending — set it after deploy.
 */
const CONFIG = {
  // Human-readable network name shown in the UI.
  chainName: "Aevum Testnet",

  // QDay Aevum testnet chain ID (0xABE5).
  chainId: 44005,

  // HTTPS RPC endpoint for the Aevum testnet (no WebSocket).
  rpcUrl: "https://rpc-test.qday.info",

  // Block explorer base URL. Used only to link transactions.
  explorerUrl: "https://explorer-test.qday.info",

  // tUSD8 token contract address on the testnet (6 decimals).
  tokenAddress: "0x456569838f1d43009A91ebA4263147Afd7233483",

  // TODO (after deploy): the deployed PayablesAgent contract address.
  contractAddress: "0x3364c82dE7934b5014B9f4aDB43B1EB204198d3C",

  // Decimals of tUSD8, confirmed from the token contract / starter kit.
  tokenDecimals: 6,

  // How far back to scan for InvoicePaid / InvoiceCreated events
  // when building the transaction history view (in blocks).
  // NOTE: Aevum's eth_getLogs caps at 1,000 blocks per call, so app.js
  // scans this range in 1,000-block chunks (queryFilterChunked).
  historyLookbackBlocks: 10000,
};
