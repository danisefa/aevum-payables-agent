// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/PayablesAgent.sol";
import "./mocks/MockUSD8.sol";

/// @notice Test suite for PayablesAgent.
/// @dev Amounts are in the mock token's smallest unit (8 decimals).
///      1 tUSD8 == 100_000_000 units.
contract PayablesAgentTest is Test {
    PayablesAgent public payables;
    MockUSD8 public token;

    address public payer = makeAddr("payer");
    address public payee = makeAddr("payee");
    address public agent = makeAddr("agent");
    address public stranger = makeAddr("stranger");

    uint256 public constant ONE = 100_000_000; // 1 tUSD8
    uint256 public constant PAYER_FUNDS = 1_000 * ONE;

    function setUp() public {
        token = new MockUSD8();
        payables = new PayablesAgent(address(token));
        token.mint(payer, PAYER_FUNDS);
        // Payer approves the contract once; every payment path uses it.
        vm.prank(payer);
        token.approve(address(payables), type(uint256).max);
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    function _createInvoice(uint256 amount)
        internal
        returns (uint256 id)
    {
        return _createInvoice(payer, payee, amount);
    }

    function _createInvoice(address p, address q, uint256 amount)
        internal
        returns (uint256 id)
    {
        vm.prank(q);
        id = payables.createInvoice(
            p, q, amount, "test invoice", block.timestamp + 7 days
        );
    }

    function _authorizeAgent(uint256 cap, uint256 expiry) internal {
        vm.prank(payer);
        payables.authorizeAgent(agent, cap, expiry);
    }

    // ------------------------------------------------------------------
    // Invoice creation
    // ------------------------------------------------------------------

    function testCreateInvoiceStoresFields() public {
        uint256 due = block.timestamp + 7 days;
        vm.prank(payee);
        uint256 id = payables.createInvoice(
            payer, payee, 50 * ONE, "API credits - November", due
        );

        assertEq(id, 0);
        assertEq(payables.invoiceCount(), 1);

        PayablesAgent.Invoice memory inv = payables.getInvoice(id);
        assertEq(inv.payer, payer);
        assertEq(inv.payee, payee);
        assertEq(inv.amount, 50 * ONE);
        assertEq(inv.memo, "API credits - November");
        assertEq(inv.dueDate, due);
        assertEq(uint256(inv.status), uint256(PayablesAgent.Status.Created));
    }

    function testCreateInvoiceEmitsEvent() public {
        uint256 due = block.timestamp + 7 days;
        vm.expectEmit(true, true, true, true);
        emit PayablesAgent.InvoiceCreated(
            0, payer, payee, 50 * ONE, "API credits - November", due
        );
        vm.prank(payee);
        payables.createInvoice(
            payer, payee, 50 * ONE, "API credits - November", due
        );
    }

    function testCreateInvoiceRevertsOnZeroAmount() public {
        vm.prank(payee);
        vm.expectRevert(PayablesAgent.ZeroAmount.selector);
        payables.createInvoice(
            payer, payee, 0, "free?", block.timestamp + 7 days
        );
    }

    function testCreateInvoiceRevertsOnZeroAddress() public {
        vm.prank(payee);
        vm.expectRevert(PayablesAgent.ZeroAddress.selector);
        payables.createInvoice(
            address(0), payee, 10 * ONE, "x", block.timestamp + 7 days
        );
    }

    function testCreateInvoiceRevertsOnPastDueDate() public {
        vm.prank(payee);
        vm.expectRevert(PayablesAgent.PastDueDate.selector);
        payables.createInvoice(payer, payee, 10 * ONE, "x", block.timestamp);
    }

    function testGetInvoiceRevertsWhenMissing() public {
        vm.expectRevert(PayablesAgent.InvoiceNotFound.selector);
        payables.getInvoice(99);
    }

    // ------------------------------------------------------------------
    // Direct payment
    // ------------------------------------------------------------------

    function testPayInvoiceMovesBalancesAndFlipsStatus() public {
        uint256 id = _createInvoice(50 * ONE);

        vm.expectEmit(true, true, true, true);
        emit PayablesAgent.InvoicePaid(
            id, payer, payee, 50 * ONE, payer, false
        );
        vm.prank(payer);
        payables.payInvoice(id);

        assertEq(token.balanceOf(payer), PAYER_FUNDS - 50 * ONE);
        assertEq(token.balanceOf(payee), 50 * ONE);
        assertEq(
            uint256(payables.getInvoice(id).status),
            uint256(PayablesAgent.Status.Paid)
        );
    }

    function testDoublePayReverts() public {
        uint256 id = _createInvoice(10 * ONE);
        vm.prank(payer);
        payables.payInvoice(id);

        vm.prank(payer);
        vm.expectRevert(PayablesAgent.AlreadyPaid.selector);
        payables.payInvoice(id);
    }

    function testPayByNonPayerReverts() public {
        uint256 id = _createInvoice(10 * ONE);
        vm.prank(stranger);
        vm.expectRevert(PayablesAgent.NotPayer.selector);
        payables.payInvoice(id);
    }

    function testPayWithoutApprovalReverts() public {
        // A fresh payer who never approved the contract.
        address fresh = makeAddr("fresh");
        token.mint(fresh, 100 * ONE);
        uint256 id = _createInvoice(fresh, payee, 10 * ONE);

        vm.prank(fresh);
        vm.expectRevert("ERC20: insufficient allowance");
        payables.payInvoice(id);

        // The invoice is still unpaid afterwards.
        assertEq(
            uint256(payables.getInvoice(id).status),
            uint256(PayablesAgent.Status.Created)
        );
    }

    function testPayWithInsufficientBalanceReverts() public {
        address poor = makeAddr("poor");
        token.mint(poor, 5 * ONE);
        vm.prank(poor);
        token.approve(address(payables), type(uint256).max);
        uint256 id = _createInvoice(poor, payee, 10 * ONE);

        vm.prank(poor);
        vm.expectRevert("ERC20: insufficient balance");
        payables.payInvoice(id);
    }

    // ------------------------------------------------------------------
    // Cancellation
    // ------------------------------------------------------------------

    function testCancelInvoiceByPayee() public {
        uint256 id = _createInvoice(10 * ONE);

        vm.expectEmit(true, true, false, false);
        emit PayablesAgent.InvoiceCancelled(id, payee);
        vm.prank(payee);
        payables.cancelInvoice(id);

        assertEq(
            uint256(payables.getInvoice(id).status),
            uint256(PayablesAgent.Status.Cancelled)
        );
    }

    function testPayCancelledInvoiceReverts() public {
        uint256 id = _createInvoice(10 * ONE);
        vm.prank(payee);
        payables.cancelInvoice(id);

        vm.prank(payer);
        vm.expectRevert(PayablesAgent.AlreadyCancelled.selector);
        payables.payInvoice(id);
    }

    function testCancelByNonPayeeReverts() public {
        uint256 id = _createInvoice(10 * ONE);
        vm.prank(payer);
        vm.expectRevert(PayablesAgent.NotPayee.selector);
        payables.cancelInvoice(id);
    }

    function testCancelPaidInvoiceReverts() public {
        uint256 id = _createInvoice(10 * ONE);
        vm.prank(payer);
        payables.payInvoice(id);

        vm.prank(payee);
        vm.expectRevert(PayablesAgent.AlreadyPaid.selector);
        payables.cancelInvoice(id);
    }

    // ------------------------------------------------------------------
    // Agent allowance: happy path and cap enforcement
    // ------------------------------------------------------------------

    function testAgentPaysWithinCap() public {
        uint256 id = _createInvoice(60 * ONE);
        _authorizeAgent(100 * ONE, block.timestamp + 1 days);

        vm.expectEmit(true, true, true, true);
        emit PayablesAgent.InvoicePaid(
            id, payer, payee, 60 * ONE, agent, true
        );
        vm.prank(agent);
        payables.payInvoiceAsAgent(id);

        assertEq(token.balanceOf(payer), PAYER_FUNDS - 60 * ONE);
        assertEq(token.balanceOf(payee), 60 * ONE);
        assertEq(
            uint256(payables.getInvoice(id).status),
            uint256(PayablesAgent.Status.Paid)
        );

        PayablesAgent.AgentAllowance memory a =
            payables.getAgentAllowance(payer, agent);
        assertEq(a.spent, 60 * ONE);
        assertEq(payables.agentRemaining(payer, agent), 40 * ONE);
    }

    function testAgentCapIsCumulativeAcrossInvoices() public {
        uint256 first = _createInvoice(60 * ONE);
        uint256 second = _createInvoice(50 * ONE);
        _authorizeAgent(100 * ONE, block.timestamp + 1 days);

        vm.prank(agent);
        payables.payInvoiceAsAgent(first);

        // 60 spent + 50 new > 100 cap, so the second payment reverts.
        vm.prank(agent);
        vm.expectRevert(PayablesAgent.AllowanceExceeded.selector);
        payables.payInvoiceAsAgent(second);

        // The second invoice is still open and the payer can pay it.
        vm.prank(payer);
        payables.payInvoice(second);
        assertEq(token.balanceOf(payee), 110 * ONE);
    }

    function testAgentCannotPayOverCapInOneInvoice() public {
        uint256 id = _createInvoice(150 * ONE);
        _authorizeAgent(100 * ONE, block.timestamp + 1 days);

        vm.prank(agent);
        vm.expectRevert(PayablesAgent.AllowanceExceeded.selector);
        payables.payInvoiceAsAgent(id);
    }

    function testAgentPaysExactCap() public {
        uint256 id = _createInvoice(100 * ONE);
        _authorizeAgent(100 * ONE, block.timestamp + 1 days);

        vm.prank(agent);
        payables.payInvoiceAsAgent(id);

        assertEq(payables.agentRemaining(payer, agent), 0);
    }

    // ------------------------------------------------------------------
    // Agent allowance: expiry and revocation
    // ------------------------------------------------------------------

    function testAgentPaymentAfterExpiryReverts() public {
        uint256 id = _createInvoice(10 * ONE);
        _authorizeAgent(100 * ONE, block.timestamp + 1 days);

        vm.warp(block.timestamp + 2 days);
        vm.prank(agent);
        vm.expectRevert(PayablesAgent.AllowanceExpired.selector);
        payables.payInvoiceAsAgent(id);

        assertEq(payables.agentRemaining(payer, agent), 0);
    }

    function testRevokedAgentCannotPay() public {
        uint256 id = _createInvoice(10 * ONE);
        _authorizeAgent(100 * ONE, block.timestamp + 1 days);

        vm.prank(payer);
        payables.revokeAgent(agent);

        vm.prank(agent);
        vm.expectRevert(PayablesAgent.AgentNotAuthorized.selector);
        payables.payInvoiceAsAgent(id);

        // The payer themself can still pay.
        vm.prank(payer);
        payables.payInvoice(id);
    }

    function testUnauthorizedAgentCannotPay() public {
        uint256 id = _createInvoice(10 * ONE);
        // No authorization at all for `agent`.
        vm.prank(agent);
        vm.expectRevert(PayablesAgent.AgentNotAuthorized.selector);
        payables.payInvoiceAsAgent(id);
    }

    function testRevokeUnAuthorizedAgentReverts() public {
        vm.prank(payer);
        vm.expectRevert(PayablesAgent.AgentNotAuthorized.selector);
        payables.revokeAgent(agent);
    }

    function testReAuthorizeResetsSpent() public {
        uint256 first = _createInvoice(60 * ONE);
        _authorizeAgent(100 * ONE, block.timestamp + 1 days);
        vm.prank(agent);
        payables.payInvoiceAsAgent(first);

        // Re-authorizing gives the agent a fresh cap and zero spent.
        _authorizeAgent(100 * ONE, block.timestamp + 2 days);
        uint256 second = _createInvoice(90 * ONE);
        vm.prank(agent);
        payables.payInvoiceAsAgent(second);

        assertEq(token.balanceOf(payee), 150 * ONE);
    }

    function testAuthorizeAgentValidation() public {
        vm.prank(payer);
        vm.expectRevert(PayablesAgent.ZeroAddress.selector);
        payables.authorizeAgent(address(0), 10 * ONE, block.timestamp + 1 days);

        vm.prank(payer);
        vm.expectRevert(PayablesAgent.ZeroAmount.selector);
        payables.authorizeAgent(agent, 0, block.timestamp + 1 days);

        vm.prank(payer);
        vm.expectRevert(PayablesAgent.PastDueDate.selector);
        payables.authorizeAgent(agent, 10 * ONE, block.timestamp);
    }

    // ------------------------------------------------------------------
    // Fuzz: any amount the payer can afford settles exactly
    // ------------------------------------------------------------------

    function testFuzz_PayInvoice(uint96 amountRaw) public {
        uint256 amount = bound(uint256(amountRaw), 1, PAYER_FUNDS);
        uint256 id = _createInvoice(amount);

        vm.prank(payer);
        payables.payInvoice(id);

        assertEq(token.balanceOf(payer), PAYER_FUNDS - amount);
        assertEq(token.balanceOf(payee), amount);
        assertEq(
            uint256(payables.getInvoice(id).status),
            uint256(PayablesAgent.Status.Paid)
        );
    }

    function testFuzz_AgentCapBoundary(uint96 capRaw, uint96 amountRaw)
        public
    {
        uint256 cap = bound(uint256(capRaw), 1, PAYER_FUNDS);
        uint256 amount = bound(uint256(amountRaw), 1, PAYER_FUNDS);
        uint256 id = _createInvoice(amount);
        _authorizeAgent(cap, block.timestamp + 1 days);

        vm.prank(agent);
        if (amount > cap) {
            vm.expectRevert(PayablesAgent.AllowanceExceeded.selector);
            payables.payInvoiceAsAgent(id);
        } else {
            payables.payInvoiceAsAgent(id);
            assertEq(payables.agentRemaining(payer, agent), cap - amount);
        }
    }
}
