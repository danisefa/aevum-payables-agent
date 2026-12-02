// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Aevum Payables Agent
/// @notice A stablecoin payables registry for humans and AI agents on Aevum.
/// @dev Invoices are requests for payment in a single ERC-20 stablecoin
///      (tUSD8 on the Aevum testnet). The contract never custodies funds:
///      paying an invoice pulls the stablecoin straight from the payer to
///      the payee with `transferFrom`, so the payer must approve this
///      contract first. An owner can also authorize an AI agent address
///      with a spend cap and an expiry; the agent may then pay that
///      owner's invoices, but only up to the cap, only before expiry,
///      and only until the owner revokes the authorization. That is the
///      least-privilege control surface: a compromised or buggy agent can
///      never drain the owner, it can only spend what was explicitly
///      allowed, for as long as it was allowed.
///
///      Original work written for the Aevum Builder Challenge #1
///      (DoraHacks). No code was copied from any existing payment
///      contract.
interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
}

contract PayablesAgent {
    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice Lifecycle of an invoice. An invoice is Created, then either
    ///         Paid (exactly once) or Cancelled (only while Created).
    enum Status {
        Created,
        Paid,
        Cancelled
    }

    /// @notice A request for payment.
    /// @param payer    Address expected to pay (human or agent owner).
    /// @param payee    Address that receives the stablecoin on payment.
    /// @param amount   Amount in the stablecoin's smallest unit.
    /// @param memo     Human-readable note, e.g. "API credits — November".
    /// @param dueDate  Unix timestamp the invoice is due. Informational:
    ///                 paying late is still allowed, the date is not
    ///                 enforced on payment.
    /// @param status   Current lifecycle state.
    /// @param createdAt Block timestamp the invoice was created.
    struct Invoice {
        address payer;
        address payee;
        uint256 amount;
        string memo;
        uint256 dueDate;
        Status status;
        uint256 createdAt;
    }

    /// @notice A scoped spending authorization for one agent.
    /// @param cap     Maximum total the agent may ever spend for the owner.
    /// @param spent   Total the agent has already spent.
    /// @param expiry  Unix timestamp after which the authorization is dead.
    /// @param active  False once revoked (or never authorized).
    struct AgentAllowance {
        uint256 cap;
        uint256 spent;
        uint256 expiry;
        bool active;
    }

    // ------------------------------------------------------------------
    // Errors (cheaper and clearer than revert strings)
    // ------------------------------------------------------------------

    error ZeroAddress();
    error ZeroAmount();
    error PastDueDate();
    error InvoiceNotFound();
    error NotPayer();
    error NotPayee();
    error AlreadyPaid();
    error AlreadyCancelled();
    error AgentNotAuthorized();
    error AllowanceExpired();
    error AllowanceExceeded();
    error TokenTransferFailed();

    // ------------------------------------------------------------------
    // Events (the frontend reads history from these)
    // ------------------------------------------------------------------

    event InvoiceCreated(
        uint256 indexed id,
        address indexed payer,
        address indexed payee,
        uint256 amount,
        string memo,
        uint256 dueDate
    );
    // @dev Only three parameters may be indexed: id, payer, payee.
    //      paidBy and paidByAgent travel in the event data instead.
    event InvoicePaid(
        uint256 indexed id,
        address indexed payer,
        address indexed payee,
        uint256 amount,
        address paidBy,
        bool paidByAgent
    );
    event InvoiceCancelled(uint256 indexed id, address indexed cancelledBy);
    event AgentAuthorized(
        address indexed owner, address indexed agent, uint256 cap, uint256 expiry
    );
    event AgentRevoked(address indexed owner, address indexed agent);

    // ------------------------------------------------------------------
    // Storage
    // ------------------------------------------------------------------

    /// @notice The stablecoin used for every payment (tUSD8 on testnet).
    IERC20 public immutable token;

    /// @notice All invoices, in creation order. `id` is the array index.
    Invoice[] public invoices;

    /// @notice owner => agent => allowance.
    mapping(address => mapping(address => AgentAllowance)) public agentAllowances;

    /// @notice Simple reentrancy lock. The only external calls this
    ///         contract makes are ERC-20 `transferFrom` calls, but the
    ///         lock costs almost nothing and removes a whole class of
    ///         risk if the token ever behaves unexpectedly.
    uint256 private _locked;

    // ------------------------------------------------------------------
    // Constructor
    // ------------------------------------------------------------------

    /// @param token_ Address of the stablecoin (tUSD8). Must not be zero.
    constructor(address token_) {
        if (token_ == address(0)) revert ZeroAddress();
        token = IERC20(token_);
        _locked = 1;
    }

    // ------------------------------------------------------------------
    // Modifiers
    // ------------------------------------------------------------------

    modifier nonReentrant() {
        require(_locked == 1, "ReentrancyGuard: reentrant call");
        _locked = 2;
        _;
        _locked = 1;
    }

    // ------------------------------------------------------------------
    // Invoices
    // ------------------------------------------------------------------

    /// @notice Create an invoice asking `payer` to pay `payee` `amount`.
    /// @dev Anyone may create an invoice (typically the payee, or an
    ///      agent acting for the payee). The payer is recorded but is not
    ///      required to have approved anything at creation time.
    /// @return id The new invoice id (its index in `invoices`).
    function createInvoice(
        address payer,
        address payee,
        uint256 amount,
        string calldata memo,
        uint256 dueDate
    ) external returns (uint256 id) {
        if (payer == address(0) || payee == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (dueDate <= block.timestamp) revert PastDueDate();

        id = invoices.length;
        invoices.push(
            Invoice({
                payer: payer,
                payee: payee,
                amount: amount,
                memo: memo,
                dueDate: dueDate,
                status: Status.Created,
                createdAt: block.timestamp
            })
        );

        emit InvoiceCreated(id, payer, payee, amount, memo, dueDate);
    }

    /// @notice Pay an invoice directly as its payer.
    /// @dev Pulls `amount` of the stablecoin from the payer to the
    ///      payee. The payer must have approved this contract for at
    ///      least `amount` beforehand.
    function payInvoice(uint256 id) external nonReentrant {
        Invoice storage invoice = _createdInvoice(id);
        if (msg.sender != invoice.payer) revert NotPayer();
        _settle(invoice, id, msg.sender, false);
    }

    /// @notice Pay an invoice as an authorized agent of the payer.
    /// @dev The caller must hold an active allowance from the payer
    ///      with enough remaining cap and an unexpired deadline. The
    ///      spent amount is recorded before the token transfer so a
    ///      reentrant call cannot spend the same cap twice.
    function payInvoiceAsAgent(uint256 id) external nonReentrant {
        Invoice storage invoice = _createdInvoice(id);
        AgentAllowance storage allowance =
            agentAllowances[invoice.payer][msg.sender];

        if (!allowance.active) revert AgentNotAuthorized();
        if (block.timestamp > allowance.expiry) revert AllowanceExpired();
        if (allowance.spent + invoice.amount > allowance.cap) {
            revert AllowanceExceeded();
        }

        allowance.spent += invoice.amount;
        _settle(invoice, id, msg.sender, true);
    }

    /// @notice Cancel an invoice while it is still unpaid.
    /// @dev Only the payee may cancel: they issued the request, so only
    ///      they can withdraw it. A paid invoice can never be cancelled.
    function cancelInvoice(uint256 id) external {
        Invoice storage invoice = _createdInvoice(id);
        if (msg.sender != invoice.payee) revert NotPayee();
        invoice.status = Status.Cancelled;
        emit InvoiceCancelled(id, msg.sender);
    }

    /// @notice Read one invoice by id.
    function getInvoice(uint256 id) external view returns (Invoice memory) {
        if (id >= invoices.length) revert InvoiceNotFound();
        return invoices[id];
    }

    /// @notice Total number of invoices ever created.
    function invoiceCount() external view returns (uint256) {
        return invoices.length;
    }

    // ------------------------------------------------------------------
    // Agent allowances
    // ------------------------------------------------------------------

    /// @notice Authorize (or re-authorize) an agent to pay your invoices.
    /// @dev Re-authorizing resets `spent` to zero and replaces the cap
    ///      and expiry. Set a tight cap and a short expiry: the agent can
    ///      never spend more than `cap` in total, and never after
    ///      `expiry`, even if you forget to revoke it.
    function authorizeAgent(address agent, uint256 cap, uint256 expiry)
        external
    {
        if (agent == address(0)) revert ZeroAddress();
        if (cap == 0) revert ZeroAmount();
        if (expiry <= block.timestamp) revert PastDueDate();

        agentAllowances[msg.sender][agent] = AgentAllowance({
            cap: cap,
            spent: 0,
            expiry: expiry,
            active: true
        });

        emit AgentAuthorized(msg.sender, agent, cap, expiry);
    }

    /// @notice Revoke an agent immediately. Any in-flight payment after
    ///         this call reverts, and the cap can never be spent again
    ///         unless the owner re-authorizes the agent.
    function revokeAgent(address agent) external {
        if (!agentAllowances[msg.sender][agent].active) {
            revert AgentNotAuthorized();
        }
        delete agentAllowances[msg.sender][agent];
        emit AgentRevoked(msg.sender, agent);
    }

    /// @notice Read an owner's allowance for one agent.
    function getAgentAllowance(address owner, address agent)
        external
        view
        returns (AgentAllowance memory)
    {
        return agentAllowances[owner][agent];
    }

    /// @notice Remaining spendable amount for an agent, zero when the
    ///         allowance is inactive or expired.
    function agentRemaining(address owner, address agent)
        external
        view
        returns (uint256)
    {
        AgentAllowance memory allowance = agentAllowances[owner][agent];
        if (!allowance.active || block.timestamp > allowance.expiry) {
            return 0;
        }
        return allowance.cap - allowance.spent;
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    /// @dev Load an invoice and require it to still be awaiting payment.
    function _createdInvoice(uint256 id)
        internal
        view
        returns (Invoice storage invoice)
    {
        if (id >= invoices.length) revert InvoiceNotFound();
        invoice = invoices[id];
        if (invoice.status == Status.Paid) revert AlreadyPaid();
        if (invoice.status == Status.Cancelled) revert AlreadyCancelled();
    }

    /// @dev Move the funds and flip the invoice to Paid. Shared by the
    ///      direct and agent payment paths so the two can never drift.
    ///      State and event first, token call last (checks-effects-
    ///      interactions): if the transfer reverts or returns false,
    ///      the whole transaction — status change and event included —
    ///      rolls back, so a failed payment never leaves a Paid invoice.
    function _settle(
        Invoice storage invoice,
        uint256 id,
        address paidBy,
        bool paidByAgent
    ) internal {
        invoice.status = Status.Paid;

        emit InvoicePaid(
            id, invoice.payer, invoice.payee, invoice.amount, paidBy, paidByAgent
        );

        bool ok =
            token.transferFrom(invoice.payer, invoice.payee, invoice.amount);
        if (!ok) revert TokenTransferFailed();
    }
}
