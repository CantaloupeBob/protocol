// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {CoreWriterLib} from "@hyper-evm-lib/src/CoreWriterLib.sol";
import {PrecompileLib} from "@hyper-evm-lib/src/PrecompileLib.sol";
import {HLConstants} from "@hyper-evm-lib/src/common/HLConstants.sol";
import {HLConversions} from "@hyper-evm-lib/src/common/HLConversions.sol";

import {IAccountFactory} from "src/interfaces/IAccountFactory.sol";
import {IAccount} from "src/interfaces/IAccount.sol";
import {IAddressRegistry} from "src/interfaces/IAddressRegistry.sol";
import {ICreditor} from "src/interfaces/ICreditor.sol";

contract Account is IAccount, Initializable, OwnableUpgradeable {
    using SafeERC20 for IERC20;

    error Account__ZA();
    error Account__CannotRenounceOwnership();
    error Account__CannotTransferOwnership();
    error Account__InvalidCreditor();
    error Account__InsufficientColValue();
    error Account__CoreNotActivated();
    error Account__NotCreditor();
    error Account__LoanMismatch();
    error Account__ZeroAmount();
    error Account__MarginTooLow();
    error Account__InsufficientCoreBalance();
    error Account__InLiquidation();

    struct Loan {
        address creditor;
        address colAsset;
        uint256 colAmount;
    }

    /// @notice How long a Core -> EVM bridge counts as already withdrawn. CoreWriter actions land asynchronously, so
    /// until then the Core precompiles still show the old balance; without this, a borrower could bridge out and
    /// borrow (or bridge out twice) against the same Core funds in one transaction.
    uint256 public constant CORE_EXIT_WINDOW = 1 minutes;
    /// @notice Smallest non-zero margin (USDC, 6 decimals) a borrow may send to Hyperliquid.
    uint256 public constant MIN_MARGIN = 10e6;
    /// @dev Testnet workaround: EVM -> Core bridging doesn't credit accounts there, so margin goes to this EOA, which
    /// pays the same amount out on Core (be-protocol's FunderForwarder).
    address public constant FUNDER_EOA = 0xadDC5336169ef173709b47A604c144bE0b4fD539;

    IAddressRegistry immutable REGISTRY;

    Loan public loan;
    uint256 private pendingCoreExit;
    uint40 private pendingCoreExitAt;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor(address addressRegistry) {
        require(addressRegistry != address(0), Account__ZA());
        _disableInitializers();
        REGISTRY = IAddressRegistry(addressRegistry);
    }

    function initialize(address owner) external initializer {
        __Ownable_init(owner);
    }

    function depositCol(address creditor, address colAsset, uint256 amount) public onlyOwner {
        _bindLoan(creditor, colAsset);
        loan.colAmount += amount;
        IERC20(colAsset).safeTransferFrom(msg.sender, address(this), amount);
        emit CollateralDeposited(creditor, colAsset, amount);
    }

    function withdrawCol(address creditor, address colAsset, uint256 amount) public onlyOwner {
        ICreditor market = ICreditor(creditor);
        require(REGISTRY.resolveCreditor(market.asset()) == creditor, Account__InvalidCreditor());

        require(creditor == loan.creditor && colAsset == loan.colAsset, Account__LoanMismatch());
        require(amount <= loan.colAmount, Account__InsufficientColValue());

        uint256 debt = market.currentDebt(address(this));
        if (amount > 0 && debt > 0) {
            market.validateWithdrawal(loan.colAmount - amount, debt);
        }

        loan.colAmount -= amount;
        IERC20(colAsset).safeTransfer(msg.sender, amount);
        emit CollateralWithdrawn(creditor, colAsset, amount);
    }

    function borrow(address creditor, address debtAsset, uint256 borrowAmount, uint256 marginAmount) public onlyOwner {
        require(creditor == loan.creditor && debtAsset == ICreditor(creditor).asset(), Account__LoanMismatch());
        require(marginAmount == 0 || marginAmount >= MIN_MARGIN, Account__MarginTooLow());
        ICreditor(creditor).borrow(borrowAmount);
        uint256 loanAmount = borrowAmount - marginAmount;

        IERC20(debtAsset).safeTransfer(msg.sender, loanAmount);
        bool marginToPerp;
        if (marginAmount > 0) {
            /// @NOTICE - There is a bug in HYPEREVM<>CORE testnet where brdged funds EVM -> CORE
            /// on Hyperliquid testnet will not be received. So the following address is a work around
            IERC20(debtAsset).safeTransfer(FUNDER_EOA, marginAmount);
            marginToPerp = true;
            // marginToPerp = PrecompileLib.coreUserExists(address(this));
            // if (marginToPerp) {
            //     CoreWriterLib.bridgeUsdcToCoreFor(address(this), marginAmount, HLConstants.DEFAULT_PERP_DEX);
            // } else {
            //     CoreWriterLib.bridgeToCore(HLConstants.usdc(), marginAmount);
            // }
        }
        emit Borrowed(creditor, borrowAmount, marginAmount, marginToPerp);
    }

    /// @param repayAmount Pass `type(uint256).max` to repay the full debt, including interest accrued up to this block.
    function repay(address debtAsset, uint256 repayAmount) public onlyOwner {
        address creditor = REGISTRY.resolveCreditor(debtAsset);
        if (repayAmount == type(uint256).max) repayAmount = ICreditor(creditor).currentDebt(address(this));
        IERC20(debtAsset).safeTransferFrom(msg.sender, address(this), repayAmount);
        IERC20(debtAsset).forceApprove(creditor, repayAmount);
        ICreditor(creditor).repay(repayAmount);
        emit Repaid(creditor, repayAmount);
    }

    function depositBorrow(
        address colAsset,
        address debtAsset,
        uint256 colAmount,
        uint256 borrowAmount,
        uint256 marginAmount
    ) external {
        address creditor = REGISTRY.resolveCreditor(debtAsset);
        depositCol(creditor, colAsset, colAmount);
        borrow(creditor, debtAsset, borrowAmount, marginAmount);
    }

    function repayWithdraw(address colAsset, address debtAsset, uint256 colAmount, uint256 repayAmount, uint256)
        external
    {
        repay(debtAsset, repayAmount);
        withdrawCol(REGISTRY.resolveCreditor(debtAsset), colAsset, colAmount);
    }

    function depositHlCoreMargin(uint256 amount, bool) external onlyOwner {
        IERC20(HLConstants.usdc()).safeTransferFrom(msg.sender, address(this), amount);
        // Testnet workaround (see FUNDER_EOA): the funder pays the user's perp balance on Core, whatever `toPerp` says.
        IERC20(HLConstants.usdc()).safeTransfer(FUNDER_EOA, amount);
        emit HlCoreMarginDeposited(amount, true);
    }

    /// @notice Moves Core perp USDC that isn't backing open positions to Core spot. `amount` has 6 decimals.
    /// @dev Lands asynchronously; bridge to EVM with `bridgeHlCoreToEvm` once the spot balance shows up.
    /// Value-neutral for the loan (Core spot and perp equity both count as collateral), so no LTV check.
    function withdrawPerpToSpot(uint64 amount) external onlyOwner {
        require(amount > 0, Account__ZeroAmount());
        require(amount <= freePerp(), Account__InsufficientCoreBalance());
        CoreWriterLib.transferUsdClass(amount, false);
        emit HlCorePerpToSpot(amount);
    }

    /// @notice Bridges Core spot USDC to this account's HyperEVM balance. `amount` is in EVM USDC units.
    /// @dev Lands asynchronously. Collect it with `withdrawUsdc`. With debt outstanding, the loan must stay within LTV
    /// without these funds. CoreWriter's bridge needs the account to hold a little HYPE on Core to pay transfer gas.
    function bridgeHlCoreToEvm(uint256 amount) external onlyOwner {
        require(amount > 0, Account__ZeroAmount());
        (uint256 spotUsdc,) = getHlCoreBalances();
        require(amount <= spotUsdc, Account__InsufficientCoreBalance());

        address creditor = loan.creditor;
        if (creditor != address(0)) {
            uint256 debt = ICreditor(creditor).currentDebt(address(this));
            if (debt > 0) ICreditor(creditor).validateCoreWithdrawal(amount, debt);
        }

        pendingCoreExit = _pendingCoreExit() + amount;
        pendingCoreExitAt = uint40(block.timestamp);
        CoreWriterLib.bridgeToEvm(HLConstants.usdc(), amount);
        emit HlCoreBridgedToEvm(amount);
    }

    /// @notice Sends USDC held by this account on HyperEVM (e.g. bridged back from Core) to the owner, who can then
    /// use it in `repay`. Blocked while the loan is being liquidated, since that USDC backs the liquidation.
    function withdrawUsdc(uint256 amount) external onlyOwner {
        require(amount > 0, Account__ZeroAmount());
        address creditor = loan.creditor;
        require(creditor == address(0) || !ICreditor(creditor).isInLiquidation(address(this)), Account__InLiquidation());
        IERC20(HLConstants.usdc()).safeTransfer(msg.sender, amount);
        emit UsdcWithdrawn(msg.sender, amount);
    }

    /// @notice Liquidation hook: moves pledged collateral to the liquidator.
    function seizeCol(address to, uint256 amount) external onlyCreditor {
        require(msg.sender == loan.creditor, Account__LoanMismatch());
        loan.colAmount -= amount;
        IERC20(loan.colAsset).safeTransfer(to, amount);
        emit CollateralSeized(to, amount);
    }

    /// @notice Liquidation hook: bridges Core spot USDC back to this account on HyperEVM.
    function bridgeUsdcToEvm(uint256 amount) external onlyCreditor {
        CoreWriterLib.bridgeToEvm(HLConstants.usdc(), amount);
        emit HlCoreBridgedToEvm(amount);
    }

    /// @notice Perp balance that isn't backing open positions (account value minus margin used).
    function freePerp() public view returns (uint64) {
        if (!PrecompileLib.coreUserExists(address(this))) return 0;
        PrecompileLib.AccountMarginSummary memory summary =
            PrecompileLib.accountMarginSummary(HLConstants.DEFAULT_PERP_DEX, address(this));
        if (summary.accountValue <= 0 || uint64(summary.accountValue) <= summary.marginUsed) return 0;
        return uint64(summary.accountValue) - summary.marginUsed;
    }

    /// @notice Liquidation hook: moves free perp balance to Core spot.
    function sweepPerpToSpot() external onlyCreditor returns (uint64 swept) {
        swept = freePerp();
        if (swept > 0) {
            CoreWriterLib.transferUsdClass(swept, false);
            emit HlCorePerpToSpot(swept);
        }
    }

    /// @notice Liquidation hook: pays out USDC held by this account.
    function sendUsdc(address to, uint256 amount) external onlyCreditor {
        IERC20(HLConstants.usdc()).safeTransfer(to, amount);
    }

    function enableTradingOnHlCore(address apiWallet, string memory apiWalletName) external onlyOwner {
        CoreWriterLib.addApiWallet(apiWallet, apiWalletName);
        emit TradingEnabled(apiWallet, apiWalletName);
    }

    /// @notice Returns available Core USDC spot and net perp equity in EVM USDC units.
    /// @dev The perp equity is signed and includes idle perp margin and net position PnL. Spot excludes USDC that
    /// `bridgeHlCoreToEvm` has submitted but Core hasn't applied yet.
    function getHlCoreBalances() public view returns (uint256, int256) {
        if (!PrecompileLib.coreUserExists(address(this))) return (0, 0);

        PrecompileLib.SpotBalance memory spotBalance =
            PrecompileLib.spotBalance(address(this), HLConstants.USDC_TOKEN_INDEX);
        uint64 availableSpotWei = spotBalance.total > spotBalance.hold ? spotBalance.total - spotBalance.hold : 0;
        uint256 spotUsdc = HLConversions.weiToEvm(HLConstants.USDC_TOKEN_INDEX, availableSpotWei);
        uint256 pendingExit = _pendingCoreExit();
        spotUsdc = spotUsdc > pendingExit ? spotUsdc - pendingExit : 0;
        int64 accountValue =
            PrecompileLib.accountMarginSummary(HLConstants.DEFAULT_PERP_DEX, address(this)).accountValue;
        int256 signedAccountValue = int256(accountValue);
        uint256 absoluteAccountValue =
            signedAccountValue < 0 ? uint256(-signedAccountValue) : uint256(signedAccountValue);
        uint64 perpValueWei = HLConversions.perpToWei(uint64(absoluteAccountValue));
        uint256 perpValueUsdc = HLConversions.weiToEvm(HLConstants.USDC_TOKEN_INDEX, perpValueWei);
        int256 perpEquityUsdc = signedAccountValue < 0 ? -int256(perpValueUsdc) : int256(perpValueUsdc);

        return (spotUsdc, perpEquityUsdc);
    }

    function transferOwnership(address) public view override onlyOwner {
        revert Account__CannotTransferOwnership();
    }

    function renounceOwnership() public view override onlyOwner {
        revert Account__CannotRenounceOwnership();
    }

    /// @dev Core -> EVM bridged amount that Core may not have applied yet; zero once the window has passed.
    function _pendingCoreExit() private view returns (uint256) {
        return block.timestamp < uint256(pendingCoreExitAt) + CORE_EXIT_WINDOW ? pendingCoreExit : 0;
    }

    /// @dev An account has a single loan. Its creditor and collateral asset can only change once it has no collateral and no debt.
    function _bindLoan(address creditor, address colAsset) private {
        require(REGISTRY.resolveCreditor(ICreditor(creditor).asset()) == creditor, Account__InvalidCreditor());
        if (loan.creditor == creditor && loan.colAsset == colAsset) return;

        require(
            loan.colAmount == 0
                && (loan.creditor == address(0) || ICreditor(loan.creditor).currentDebt(address(this)) == 0),
            Account__LoanMismatch()
        );
        loan.creditor = creditor;
        loan.colAsset = colAsset;
    }

    modifier onlyCreditor() {
        require(REGISTRY.resolveCreditor(ICreditor(msg.sender).asset()) == msg.sender, Account__NotCreditor());
        _;
    }
}
