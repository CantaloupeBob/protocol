// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Vm} from "forge-std/Vm.sol";

import {BaseTest} from "test/BaseTest.t.sol";
import {HLConstants} from "@hyper-evm-lib/src/common/HLConstants.sol";
import {HLConversions} from "@hyper-evm-lib/src/common/HLConversions.sol";
import {CoreSimulatorLib} from "@hyper-evm-lib/test/simulation/CoreSimulatorLib.sol";

import {Account as ProtoAccount} from "src/Account.sol";
import {IAccount} from "src/interfaces/IAccount.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @dev Owner-initiated Core -> EVM exits (perp -> spot -> EVM -> wallet) and the events the backend indexes.
contract CoreExitTest is BaseTest {
    using SafeERC20 for IERC20;

    Vm.Wallet user;
    ProtoAccount account;
    address liquidator = makeAddr("liquidator");

    function setUp() public override {
        user = vm.createWallet("user");
        BaseTest.setUp();
        account = ProtoAccount(_createAccount(user));
        _increaseBal(USDC, liquidator, 1_000_000e6);
        vm.prank(liquidator);
        IERC20(USDC).forceApprove(address(creditor), type(uint256).max);
    }

    function _setCoreSpot(uint256 usdc) internal {
        CoreSimulatorLib.forceAccountActivation(address(account));
        CoreSimulatorLib.forceSpotBalance(
            address(account), HLConstants.USDC_TOKEN_INDEX, HLConversions.evmToWei(USDC, usdc)
        );
    }

    /// @dev 5_000 of collateral value, 4_000 borrowed, 1_000 USDC in Core spot (6_000 total vs 5_333 required at 75% LTV).
    function _openLeveragedLoan() internal {
        uint256 colAmount = _col(50e18);
        _setCoreSpot(1_000e6);
        _increaseBal(COLLATERAL, user.addr, colAmount);
        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), colAmount);
        account.depositBorrow(COLLATERAL, USDC, colAmount, 4_000e6, 0);
        vm.stopPrank();
    }

    function _spot() internal view returns (uint256 spot) {
        (spot,) = account.getHlCoreBalances();
    }

    // ───────────────────────────── events ─────────────────────────────

    function test_factoryIndexesOwnerAndAccount() external {
        Vm.Wallet memory other = vm.createWallet("other");
        vm.recordLogs();
        address created = _createAccount(other);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        bool found;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter != address(accountFactory)) continue;
            if (logs[i].topics[0] != keccak256("CreateAccount(address,address)")) continue;
            assertEq(logs[i].topics.length, 3);
            assertEq(address(uint160(uint256(logs[i].topics[1]))), other.addr);
            assertEq(address(uint160(uint256(logs[i].topics[2]))), created);
            found = true;
        }
        assertTrue(found, "CreateAccount not emitted");
    }

    function test_firstBorrowEmitsMarginForwardedToFunder() external {
        uint256 colAmount = _col(50e18);
        _increaseBal(COLLATERAL, user.addr, colAmount);

        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), colAmount);

        vm.expectEmit(true, true, false, true, address(account));
        emit IAccount.CollateralDeposited(address(creditor), COLLATERAL, colAmount);
        vm.expectEmit(true, false, false, true, address(account));
        emit IAccount.Borrowed(address(creditor), 1_000e6, 500e6, true);
        account.depositBorrow(COLLATERAL, USDC, colAmount, 1_000e6, 500e6);
        vm.stopPrank();
    }

    function test_borrowEmitsMarginGoingStraightToPerpOnceActivated() external {
        uint256 colAmount = _col(50e18);
        _increaseBal(COLLATERAL, user.addr, colAmount);
        CoreSimulatorLib.forceAccountActivation(address(account));

        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), colAmount);
        vm.expectEmit(true, false, false, true, address(account));
        emit IAccount.Borrowed(address(creditor), 1_000e6, 500e6, true);
        account.depositBorrow(COLLATERAL, USDC, colAmount, 1_000e6, 500e6);
        vm.stopPrank();
    }

    function test_marginTradingRepayAndWithdrawEmitEvents() external {
        uint256 colAmount = _col(50e18);
        address apiWallet = makeAddr("apiWallet");
        _increaseBal(COLLATERAL, user.addr, colAmount);
        _increaseBal(USDC, user.addr, 2_000e6);
        CoreSimulatorLib.forceAccountActivation(address(account));

        vm.startPrank(user.addr);
        IERC20(COLLATERAL).forceApprove(address(account), colAmount);
        IERC20(USDC).forceApprove(address(account), type(uint256).max);
        account.depositBorrow(COLLATERAL, USDC, colAmount, 1_000e6, 0);

        vm.expectEmit(true, false, false, true, address(account));
        emit IAccount.HlCoreMarginDeposited(100e6, true);
        account.depositHlCoreMargin(100e6, true);

        vm.expectEmit(true, false, false, true, address(account));
        emit IAccount.TradingEnabled(apiWallet, "ap-test");
        account.enableTradingOnHlCore(apiWallet, "ap-test");

        vm.expectEmit(true, false, false, true, address(account));
        emit IAccount.Repaid(address(creditor), 1_000e6);
        vm.expectEmit(true, true, false, true, address(account));
        emit IAccount.CollateralWithdrawn(address(creditor), COLLATERAL, colAmount);
        account.repayWithdraw(COLLATERAL, USDC, colAmount, 1_000e6, 0);
        vm.stopPrank();
    }

    // ─────────────────────────── perp -> spot ───────────────────────────

    function test_ownerCanMoveFreePerpToSpot() external {
        CoreSimulatorLib.forceAccountActivation(address(account));
        CoreSimulatorLib.forceSpotBalance(address(account), HLConstants.USDC_TOKEN_INDEX, 0);
        CoreSimulatorLib.forcePerpBalance(address(account), 1_000e6);

        vm.expectEmit(false, false, false, true, address(account));
        emit IAccount.HlCorePerpToSpot(400e6);
        vm.prank(user.addr);
        account.withdrawPerpToSpot(400e6);
        CoreSimulatorLib.nextBlock();

        (uint256 spot, int256 perp) = account.getHlCoreBalances();
        assertEq(spot, 400e6);
        assertEq(perp, int256(600e6));
    }

    function test_perpToSpotValidatesCallerAndAmount() external {
        CoreSimulatorLib.forceAccountActivation(address(account));
        CoreSimulatorLib.forcePerpBalance(address(account), 1_000e6);

        vm.expectRevert();
        account.withdrawPerpToSpot(1e6);

        vm.startPrank(user.addr);
        vm.expectRevert(bytes4(keccak256("Account__ZeroAmount()")));
        account.withdrawPerpToSpot(0);
        vm.expectRevert(bytes4(keccak256("Account__InsufficientCoreBalance()")));
        account.withdrawPerpToSpot(1_000e6 + 1);
        vm.stopPrank();
    }

    // ─────────────────────────── spot -> EVM ───────────────────────────

    function test_ownerBridgesCoreSpotToEvmAndWithdrawsToWallet() external {
        _setCoreSpot(500e6);

        vm.expectEmit(false, false, false, true, address(account));
        emit IAccount.HlCoreBridgedToEvm(500e6);
        vm.prank(user.addr);
        account.bridgeHlCoreToEvm(500e6);
        CoreSimulatorLib.nextBlock();

        uint256 held = IERC20(USDC).balanceOf(address(account));
        assertApproxEqAbs(held, 500e6, 100);
        assertEq(IERC20(USDC).balanceOf(user.addr), 0);

        vm.expectEmit(true, false, false, true, address(account));
        emit IAccount.UsdcWithdrawn(user.addr, held);
        vm.prank(user.addr);
        account.withdrawUsdc(held);

        assertEq(IERC20(USDC).balanceOf(user.addr), held);
        assertEq(IERC20(USDC).balanceOf(address(account)), 0);
    }

    function test_bridgeAndWithdrawAreOwnerOnlyAndValidated() external {
        _setCoreSpot(500e6);
        _increaseBal(USDC, address(account), 10e6);

        vm.startPrank(makeAddr("stranger"));
        vm.expectRevert();
        account.bridgeHlCoreToEvm(1e6);
        vm.expectRevert();
        account.withdrawUsdc(1e6);
        vm.stopPrank();

        vm.startPrank(user.addr);
        vm.expectRevert(bytes4(keccak256("Account__ZeroAmount()")));
        account.bridgeHlCoreToEvm(0);
        vm.expectRevert(bytes4(keccak256("Account__ZeroAmount()")));
        account.withdrawUsdc(0);
        vm.expectRevert(bytes4(keccak256("Account__InsufficientCoreBalance()")));
        account.bridgeHlCoreToEvm(500e6 + 1);
        vm.stopPrank();
    }

    function test_cannotBridgeOutCoreFundsThatBackTheLoan() external {
        _openLeveragedLoan();

        // 6_000 total value - 700 = 5_300 < 5_333 required
        vm.prank(user.addr);
        vm.expectRevert(bytes4(keccak256("Creditor__InsufficientColValue()")));
        account.bridgeHlCoreToEvm(700e6);

        vm.prank(user.addr);
        account.bridgeHlCoreToEvm(600e6);
    }

    function test_pendingExitCannotBeDoubleCountedWithinTheWindow() external {
        _openLeveragedLoan();

        vm.startPrank(user.addr);
        account.bridgeHlCoreToEvm(600e6);
        // Core hasn't applied it yet, but the account already treats it as gone
        assertEq(_spot(), 400e6);

        // a second exit in the same block would pass against the stale Core balance without that
        vm.expectRevert(bytes4(keccak256("Creditor__InsufficientColValue()")));
        account.bridgeHlCoreToEvm(100e6);

        // ...and so would borrowing against the funds that are on their way out
        vm.expectRevert(bytes4(keccak256("Creditor__InsufficientColValue()")));
        account.borrow(address(creditor), USDC, 100e6, 0);
        vm.stopPrank();

        CoreSimulatorLib.nextBlock();
        vm.warp(block.timestamp + account.CORE_EXIT_WINDOW());
        assertEq(_spot(), 400e6);
    }

    function test_cannotWithdrawEvmUsdcDuringLiquidation() external {
        vm.prank(user.addr);
        account.depositCol(address(creditor), COLLATERAL, 0);
        _setCoreSpot(5_000e6);
        vm.prank(user.addr);
        account.borrow(address(creditor), USDC, 3_700e6, 0);
        CoreSimulatorLib.forceSpotBalance(
            address(account), HLConstants.USDC_TOKEN_INDEX, HLConversions.evmToWei(USDC, 4_600e6)
        );
        vm.prank(liquidator);
        creditor.liquidate(address(account));
        assertTrue(creditor.isInLiquidation(address(account)));

        _increaseBal(USDC, address(account), 100e6);
        vm.prank(user.addr);
        vm.expectRevert(bytes4(keccak256("Account__InLiquidation()")));
        account.withdrawUsdc(100e6);

        vm.prank(user.addr);
        vm.expectRevert(bytes4(keccak256("Creditor__InLiquidation()")));
        account.bridgeHlCoreToEvm(100e6);
    }
}
