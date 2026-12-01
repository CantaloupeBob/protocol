// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Vm} from "forge-std/Vm.sol";

import {BaseTest} from "test/BaseTest.t.sol";

import {Account as ProtoAccount} from "src/Account.sol";
import {Creditor} from "src/Creditor.sol";
import {InterestMath} from "src/libraries/InterestMath.sol";
import {WHYPE, USDC} from "src/Constants.sol";

import {ERC4626Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC4626Upgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

contract CreditorInterestTest is BaseTest {
    using SafeERC20 for IERC20;

    uint256 private constant RAY = 1e27;
    uint256 private constant DUST = 10;
    uint256 private constant COLLATERAL_PER_BORROW = 5_000e18;

    Vm.Wallet borrowerA;
    Vm.Wallet borrowerB;
    ProtoAccount acctA;
    ProtoAccount acctB;

    address lender1 = makeAddr("lender1");
    address lender2 = makeAddr("lender2");
    address lender3 = makeAddr("lender3");
    address[3] lenders;

    function setUp() public override {
        borrowerA = vm.createWallet("borrowerA");
        borrowerB = vm.createWallet("borrowerB");
        BaseTest.setUp();

        _decreaseBal(USDC, address(creditor), IERC20(USDC).balanceOf(address(creditor)));

        acctA = ProtoAccount(_createAccount(borrowerA));
        acctB = ProtoAccount(_createAccount(borrowerB));
        lenders = [lender1, lender2, lender3];
    }

    function test_deployedStrategyUsesConfiguredRateModel() external view {
        assertEq(interestRateStrategy.baseRate(), RATE_BASE, "baseRate");
        assertEq(interestRateStrategy.rateSlope1(), RATE_SLOPE1, "slope1");
        assertEq(interestRateStrategy.rateSlope2(), RATE_SLOPE2, "slope2");
        assertEq(interestRateStrategy.optimalUsageRatio(), RATE_OPTIMAL_USAGE, "optimal");
        assertEq(interestRateStrategy.calculateBorrowRate(0), 0.04e27);
        assertEq(interestRateStrategy.calculateBorrowRate(1e27), 0.83e27);
    }

    function test_borrowRateTracksUtilizationAcrossBorrowAndRepay() external {
        _deposit(lender1, 100_000e6);

        _borrow(borrowerA, acctA, 50_000e6);
        assertEq(creditor.utilization(), 0.5e27);
        assertEq(_rate(), 0.065e27);

        _borrow(borrowerA, acctA, 30_000e6);
        assertEq(_rate(), 0.08e27);

        _borrow(borrowerA, acctA, 10_000e6);
        assertEq(_rate(), 0.455e27);

        _repay(borrowerA, acctA, 50_000e6);
        assertEq(_rate(), 0.06e27);

        _repay(borrowerA, acctA, creditor.currentDebt(address(acctA)));
        assertEq(creditor.utilization(), 0);
        assertEq(_rate(), RATE_BASE);
    }

    function test_borrowRateIsRepricedWhenLendersDepositOrWithdraw() external {
        _deposit(lender1, 100_000e6);
        _borrow(borrowerA, acctA, 50_000e6);
        assertEq(_rate(), 0.065e27);

        _deposit(lender2, 100_000e6);
        assertEq(creditor.utilization(), 0.25e27);
        assertEq(_rate(), 0.0525e27);

        vm.prank(lender2);
        creditor.withdraw(100_000e6, lender2, lender2);
        assertEq(_rate(), 0.065e27);
    }

    function test_interestAccruesAtOldRateUpToDepositThenNewRateApplies() external {
        _deposit(lender1, 100_000e6);
        _borrow(borrowerA, acctA, 50_000e6);
        _warp(100 days);

        uint256 debtAtDeposit = creditor.currentDebt(address(acctA));
        assertApproxEqAbs(debtAtDeposit, _scale(50_000e6, InterestMath.compoundedInterest(0.065e27, 100 days)), DUST);

        _deposit(lender2, 100_000e6);
        uint256 newRate = _rate();
        assertLt(newRate, 0.065e27);
        assertEq(creditor.currentDebt(address(acctA)), debtAtDeposit, "deposit must not change debt");

        _warp(100 days);
        assertApproxEqAbs(
            creditor.currentDebt(address(acctA)),
            _scale(debtAtDeposit, InterestMath.compoundedInterest(newRate, 100 days)),
            DUST
        );
    }

    function test_debtAccruesAtUtilizationRate() external {
        _deposit(lender1, 100_000e6);
        _borrow(borrowerA, acctA, 50_000e6);
        assertEq(_rate(), 0.065e27);

        _warp(365 days);

        uint256 debt = creditor.currentDebt(address(acctA));
        assertApproxEqAbs(debt, _scale(50_000e6, InterestMath.compoundedInterest(0.065e27, 365 days)), DUST);
        assertApproxEqRel(debt, 53_357_951_000, 1e12);
        assertEq(creditor.totalDebt(), debt);
    }

    function test_borrowIndexUsesEachPeriodsRate_lateBorrowerOnlyOwesInterestSinceBorrowing() external {
        _deposit(lender1, 100_000e6);
        _borrow(borrowerA, acctA, 50_000e6);
        uint256 r1 = _rate();
        assertEq(r1, 0.065e27);

        _warp(30 days);
        uint256 f1 = InterestMath.compoundedInterest(r1, 30 days);
        uint256 debtA1 = creditor.currentDebt(address(acctA));
        assertApproxEqAbs(debtA1, _scale(50_000e6, f1), DUST);

        _borrow(borrowerB, acctB, 40_000e6);
        assertApproxEqAbs(creditor.currentDebt(address(acctB)), 40_000e6, DUST);
        assertEq(creditor.currentDebt(address(acctA)), debtA1, "A debt changed by B borrowing");

        uint256 debtNow = debtA1 + 40_000e6;
        uint256 expectedUtil = InterestMath.rayDiv(debtNow, 10_000e6 + debtNow);
        uint256 r2 = _rate();
        assertGt(r2, r1);
        assertApproxEqRel(r2, interestRateStrategy.calculateBorrowRate(expectedUtil), 1e12);

        _warp(60 days);
        uint256 f2 = InterestMath.compoundedInterest(r2, 60 days);

        uint256 expectedA = 50_000e6 * InterestMath.rayMul(f1, f2) / RAY;
        uint256 expectedB = _scale(40_000e6, f2);
        assertApproxEqAbs(creditor.currentDebt(address(acctA)), expectedA, DUST);
        assertApproxEqAbs(creditor.currentDebt(address(acctB)), expectedB, DUST);
        assertApproxEqAbs(
            creditor.totalDebt(), creditor.currentDebt(address(acctA)) + creditor.currentDebt(address(acctB)), DUST
        );
    }

    function test_partialRepayReducesDebtAndInterestContinuesOnRemainderAtNewRate() external {
        _deposit(lender1, 100_000e6);
        _borrow(borrowerA, acctA, 50_000e6);
        _warp(90 days);

        uint256 debtBefore = creditor.currentDebt(address(acctA));
        assertGt(debtBefore, 50_000e6);

        _repay(borrowerA, acctA, 20_000e6);
        uint256 remaining = creditor.currentDebt(address(acctA));
        assertApproxEqAbs(remaining, debtBefore - 20_000e6, DUST);
        assertEq(creditor.totalDebt(), remaining);

        uint256 rateAfterRepay = _rate();
        assertLt(rateAfterRepay, 0.065e27);

        _warp(90 days);
        assertApproxEqAbs(
            creditor.currentDebt(address(acctA)),
            _scale(remaining, InterestMath.compoundedInterest(rateAfterRepay, 90 days)),
            DUST
        );
    }

    function test_repayingOnlyPrincipalLeavesInterestOwedAndFullRepayClearsDebt() external {
        _deposit(lender1, 100_000e6);
        _borrow(borrowerA, acctA, 50_000e6);
        _warp(180 days);

        _repay(borrowerA, acctA, 50_000e6);
        uint256 interestOwed = creditor.currentDebt(address(acctA));
        assertGt(interestOwed, 0);

        _increaseBal(USDC, borrowerA.addr, interestOwed + 1);
        vm.startPrank(borrowerA.addr);
        IERC20(USDC).forceApprove(address(acctA), interestOwed + 1);
        vm.expectRevert(Creditor.Creditor__InvalidRepayment.selector);
        acctA.repay(USDC, interestOwed + 1);
        vm.stopPrank();

        _repay(borrowerA, acctA, interestOwed);
        assertEq(creditor.currentDebt(address(acctA)), 0);
        assertEq(creditor.scaledDebt(address(acctA)), 0);
        assertEq(creditor.totalScaledDebt(), 0);
        assertEq(creditor.totalDebt(), 0);
    }

    function test_soleLenderReceivesExactlyTheInterestBorrowerPays() external {
        uint256 deposit = 100_000e6;
        uint256 shares = _deposit(lender1, deposit);
        _borrow(borrowerA, acctA, 50_000e6);
        _warp(180 days);

        uint256 debt = creditor.currentDebt(address(acctA));
        uint256 interest = debt - 50_000e6;
        assertGt(interest, 0);
        assertApproxEqAbs(creditor.convertToAssets(shares), deposit + interest, DUST);

        _repay(borrowerA, acctA, debt);
        assertEq(creditor.totalDebt(), 0);

        vm.prank(lender1);
        uint256 received = creditor.redeem(shares, lender1, lender1);
        assertApproxEqAbs(received, deposit + interest, DUST);
        assertLe(IERC20(USDC).balanceOf(address(creditor)), DUST);
    }

    function test_lateLenderIsNotDilutedAndDoesNotEarnInterestAccruedBeforeJoining() external {
        uint256 deposit = 100_000e6;
        uint256 shares1 = _deposit(lender1, deposit);
        _borrow(borrowerA, acctA, 50_000e6);
        _warp(60 days);

        uint256 claim1 = creditor.convertToAssets(shares1);
        assertGt(claim1, deposit);

        uint256 shares2 = _deposit(lender2, deposit);
        assertLt(shares2, shares1, "late lender should get fewer shares per asset");
        assertApproxEqAbs(creditor.convertToAssets(shares2), deposit, DUST);
        assertApproxEqAbs(creditor.convertToAssets(shares1), claim1, DUST);

        uint256 assetsAtJoin = creditor.totalAssets();
        _warp(120 days);
        uint256 interestSinceJoin = creditor.totalAssets() - assetsAtJoin;
        assertGt(interestSinceJoin, 0);

        uint256 totalClaims = claim1 + deposit;
        assertApproxEqAbs(
            creditor.convertToAssets(shares1), claim1 + interestSinceJoin * claim1 / totalClaims, DUST, "lender1"
        );
        assertApproxEqAbs(
            creditor.convertToAssets(shares2), deposit + interestSinceJoin * deposit / totalClaims, DUST, "lender2"
        );
        assertApproxEqAbs(
            creditor.convertToAssets(shares1) + creditor.convertToAssets(shares2), creditor.totalAssets(), DUST
        );

        _repay(borrowerA, acctA, creditor.currentDebt(address(acctA)));
        uint256 claim1Final = creditor.convertToAssets(shares1);
        uint256 claim2Final = creditor.convertToAssets(shares2);
        vm.prank(lender1);
        assertApproxEqAbs(creditor.redeem(shares1, lender1, lender1), claim1Final, DUST);
        vm.prank(lender2);
        assertApproxEqAbs(creditor.redeem(shares2, lender2, lender2), claim2Final, DUST);
        assertLe(IERC20(USDC).balanceOf(address(creditor)), DUST);
    }

    function test_lenderWithdrawalsLimitedToCashUntilBorrowerRepaysInterest() external {
        uint256 shares = _deposit(lender1, 100_000e6);
        _borrow(borrowerA, acctA, 90_000e6);
        _warp(365 days);

        uint256 claim = creditor.convertToAssets(shares);
        assertGt(claim, 100_000e6 + 10_000e6, "interest should be reflected in claim");
        assertEq(creditor.maxWithdraw(lender1), 10_000e6, "only idle cash is withdrawable");

        vm.prank(lender1);
        vm.expectRevert(
            abi.encodeWithSelector(
                ERC4626Upgradeable.ERC4626ExceededMaxWithdraw.selector, lender1, 10_000e6 + 1, 10_000e6
            )
        );
        creditor.withdraw(10_000e6 + 1, lender1, lender1);

        vm.prank(lender1);
        creditor.withdraw(10_000e6, lender1, lender1);

        _repay(borrowerA, acctA, creditor.currentDebt(address(acctA)));

        assertApproxEqAbs(creditor.maxWithdraw(lender1), claim - 10_000e6, DUST);
        uint256 remainingShares = creditor.balanceOf(lender1);
        vm.prank(lender1);
        assertApproxEqAbs(creditor.redeem(remainingShares, lender1, lender1), claim - 10_000e6, DUST);
        assertLe(IERC20(USDC).balanceOf(address(creditor)), DUST);
    }

    function test_maxRedeemIsShareBalanceWhenLiquidityIsAmple() external {
        _deposit(lender1, 100_000e6);
        _deposit(lender2, 900_000e6);
        _borrow(borrowerA, acctA, 50_000e6);
        _warp(365 days);

        assertGt(creditor.convertToAssets(1e6), 1e6, "share price should have risen");
        assertEq(creditor.maxRedeem(lender1), creditor.balanceOf(lender1));
    }

    function test_maxRedeemIsRedeemableWhenLiquidityIsConstrained() external {
        _deposit(lender1, 100_000e6);
        _borrow(borrowerA, acctA, 90_000e6);
        _warp(365 days);

        uint256 maxShares = creditor.maxRedeem(lender1);
        vm.prank(lender1);
        uint256 received = creditor.redeem(maxShares, lender1, lender1);
        assertLe(received, 10_000e6);
        assertApproxEqAbs(received, 10_000e6, DUST);
    }

    function test_multiPartyScenario_lenderClaimsAreConservedAcrossEveryEvent() external {
        uint256 deposited;
        uint256 withdrawn;
        uint256 borrowed;
        uint256 repaid;

        _lend(lender1, 100_000e6);
        deposited += 100_000e6;
        _drawDown(borrowerA, acctA, 40_000e6);
        borrowed += 40_000e6;

        _warp(10 days);
        _lend(lender2, 50_000e6);
        deposited += 50_000e6;

        _warp(10 days);
        _drawDown(borrowerB, acctB, 60_000e6);
        borrowed += 60_000e6;

        _warp(15 days);
        _unlend(lender1, 30_000e6);
        withdrawn += 30_000e6;

        _warp(15 days);
        repaid += _paydown(borrowerA, acctA, 20_000e6);

        _warp(10 days);
        _lend(lender3, 80_000e6);
        deposited += 80_000e6;

        _warp(20 days);
        repaid += _paydown(borrowerB, acctB, creditor.currentDebt(address(acctB)));

        _warp(20 days);
        repaid += _paydown(borrowerA, acctA, creditor.currentDebt(address(acctA)));
        assertEq(creditor.totalScaledDebt(), 0);

        _warp(20 days);
        _checkConservation();
        for (uint256 i; i < lenders.length; ++i) {
            address l = lenders[i];
            uint256 claim = creditor.maxWithdraw(l);
            assertApproxEqAbs(claim, creditor.convertToAssets(creditor.balanceOf(l)), DUST);
            uint256 shares = creditor.maxRedeem(l);
            vm.prank(l);
            withdrawn += creditor.redeem(shares, l, l);
        }

        assertEq(creditor.totalSupply(), 0);
        assertLe(IERC20(USDC).balanceOf(address(creditor)), DUST, "vault should be fully drained");
        assertGt(repaid, borrowed);
        assertApproxEqAbs(withdrawn - deposited, repaid - borrowed, DUST);
    }

    function _claims() private view returns (uint256[3] memory claims) {
        for (uint256 i; i < lenders.length; ++i) {
            claims[i] = creditor.convertToAssets(creditor.balanceOf(lenders[i]));
        }
    }

    function _checkConservation() private view {
        uint256 sum;
        uint256[3] memory claims = _claims();
        for (uint256 i; i < lenders.length; ++i) {
            sum += claims[i];
        }
        assertApproxEqAbs(sum, creditor.totalAssets(), DUST, "claims != totalAssets");
        assertApproxEqAbs(
            creditor.totalAssets(),
            IERC20(USDC).balanceOf(address(creditor)) + creditor.totalDebt(),
            DUST,
            "totalAssets != cash + debt"
        );
    }

    function _checkOthersUnchanged(uint256[3] memory before, address except) private view {
        uint256[3] memory afterClaims = _claims();
        for (uint256 i; i < lenders.length; ++i) {
            if (lenders[i] != except) {
                assertApproxEqAbs(afterClaims[i], before[i], DUST, vm.getLabel(lenders[i]));
            }
        }
        _checkConservation();
    }

    function _lend(address lender, uint256 amount) private {
        uint256[3] memory before = _claims();
        uint256 claimBefore = creditor.convertToAssets(creditor.balanceOf(lender));
        _deposit(lender, amount);
        assertApproxEqAbs(creditor.convertToAssets(creditor.balanceOf(lender)), claimBefore + amount, DUST);
        _checkOthersUnchanged(before, lender);
    }

    function _unlend(address lender, uint256 amount) private {
        uint256[3] memory before = _claims();
        uint256 claimBefore = creditor.convertToAssets(creditor.balanceOf(lender));
        assertGe(creditor.maxWithdraw(lender), amount);
        vm.prank(lender);
        creditor.withdraw(amount, lender, lender);
        assertApproxEqAbs(creditor.convertToAssets(creditor.balanceOf(lender)), claimBefore - amount, DUST);
        _checkOthersUnchanged(before, lender);
    }

    function _drawDown(Vm.Wallet memory w, ProtoAccount acct, uint256 amount) private {
        uint256[3] memory before = _claims();
        uint256 debtBefore = creditor.totalDebt();
        _borrow(w, acct, amount);
        assertApproxEqAbs(creditor.totalDebt(), debtBefore + amount, DUST);
        _checkOthersUnchanged(before, address(0));
    }

    function _paydown(Vm.Wallet memory w, ProtoAccount acct, uint256 amount) private returns (uint256) {
        uint256[3] memory before = _claims();
        uint256 debtBefore = creditor.totalDebt();
        _repay(w, acct, amount);
        assertApproxEqAbs(creditor.totalDebt(), debtBefore - amount, DUST);
        _checkOthersUnchanged(before, address(0));
        return amount;
    }

    function _rate() private view returns (uint256 rate) {
        (, rate,) = creditor.marketState();
    }

    function _scale(uint256 amount, uint256 factor) private pure returns (uint256) {
        return amount * factor / RAY;
    }

    function _warp(uint256 secs) private {
        vm.warp(block.timestamp + secs);
        _setOraclePrice(USDC, 1e8);
        _setOraclePrice(WHYPE, 100e8);
    }

    function _deposit(address lender, uint256 amount) private returns (uint256 shares) {
        _increaseBal(USDC, lender, amount);
        vm.startPrank(lender);
        IERC20(USDC).forceApprove(address(creditor), amount);
        shares = creditor.deposit(amount, lender);
        vm.stopPrank();
    }

    function _borrow(Vm.Wallet memory w, ProtoAccount acct, uint256 amount) private {
        _increaseBal(WHYPE, w.addr, COLLATERAL_PER_BORROW);
        vm.startPrank(w.addr);
        IERC20(WHYPE).forceApprove(address(acct), COLLATERAL_PER_BORROW);
        acct.depositBorrow(WHYPE, USDC, COLLATERAL_PER_BORROW, amount, 0);
        vm.stopPrank();
    }

    function _repay(Vm.Wallet memory w, ProtoAccount acct, uint256 amount) private {
        _increaseBal(USDC, w.addr, amount);
        vm.startPrank(w.addr);
        IERC20(USDC).forceApprove(address(acct), amount);
        acct.repay(USDC, amount);
        vm.stopPrank();
    }
}
