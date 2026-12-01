// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {ERC4626Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC4626Upgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {InterestMath} from "src/libraries/InterestMath.sol";
import {LiqMath} from "src/libraries/LiqMath.sol";

import {IAccountFactory} from "src/interfaces/IAccountFactory.sol";
import {IAccount} from "src/interfaces/IAccount.sol";
import {IInterestRateStrategy} from "src/interfaces/IInterestRateStrategy.sol";
import {IAddressRegistry} from "src/interfaces/IAddressRegistry.sol";
import {ICreditor} from "src/interfaces/ICreditor.sol";
import {IOracle} from "src/interfaces/IOracle.sol";

contract Creditor is ICreditor, ERC4626Upgradeable, OwnableUpgradeable {
    using SafeERC20 for IERC20;

    uint256 private constant RAY = 1e27;
    uint256 private constant CORE_USDC_VALUE_SCALE = 1e12;

    error Creditor__ZA();
    error Creditor__DepositCapExceeded();
    error Creditor__BorrowCapExceeded();
    error Creditor__AvailableAssetsExceeded();
    error Creditor__InvalidAccount();
    error Creditor__InvalidRepayment();
    error Creditor__InsufficientColValue();
    error Creditor__NotLiquidatable();
    error Creditor__InLiquidation();
    error Creditor__NotInLiquidation();
    error Creditor__InsufficientLiquidationFunds();
    error Creditor__NothingToBridge();

    event LiquidationStarted(address indexed account, address indexed liquidator, uint256 debtLeft);
    event LiquidationSettled(address indexed account, address indexed liquidator, uint256 repaid, uint256 bonus);

    struct InitParams {
        string name;
        string symbol;
        address asset;
        address owner;
        address interestRateStrategy;
        uint256 borrowCap;
        uint256 depositCap;
        uint256 liquidationBonus;
        uint256 liquidationThreshold;
        uint256 ltv;
    }

    struct MarketState {
        uint256 currentBorrowIndex;
        uint256 currentBorrowRate;
        uint40 lastUpdatedTimestamp;
    }

    /// @dev `bonus` is the USDC bonus owed to `liquidator` out of the Core funds bridged back to the account.
    /// `bridged` flips once Core USDC has been sent to HyperEVM, which unlocks settlement.
    struct Liquidation {
        address liquidator;
        bool bridged;
        uint256 bonus;
    }

    IAddressRegistry public immutable REGISTRY;

    IInterestRateStrategy public interestRateStrategy;
    MarketState public marketState;
    uint256 public totalScaledDebt;
    uint256 public borrowCap;
    uint256 public depositCap;
    uint256 public liquidationBonus;
    uint256 public liquidationThreshold;
    uint256 public ltv;

    mapping(address borrower => uint256) public scaledDebt;
    mapping(address borrower => Liquidation) public liquidations;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor(address addressRegistry) {
        require(addressRegistry != address(0), Creditor__ZA());
        _disableInitializers();
        REGISTRY = IAddressRegistry(addressRegistry);
    }

    function initialize(InitParams calldata params) external initializer {
        require(params.owner != address(0), Creditor__ZA());

        __Ownable_init(params.owner);
        __ERC4626_init(IERC20(params.asset));
        __ERC20_init(params.name, params.symbol);

        interestRateStrategy = IInterestRateStrategy(params.interestRateStrategy);
        borrowCap = params.borrowCap;
        depositCap = params.depositCap;
        liquidationBonus = params.liquidationBonus;
        liquidationThreshold = params.liquidationThreshold;
        ltv = params.ltv;
        marketState =
            MarketState({currentBorrowIndex: RAY, currentBorrowRate: 0, lastUpdatedTimestamp: uint40(block.timestamp)});
    }

    function borrow(address colAsset, uint256 assets) external onlyAccount {
        require(liquidations[msg.sender].liquidator == address(0), Creditor__InLiquidation());
        require(assets <= availableAssets(), Creditor__AvailableAssetsExceeded());
        require(assets + totalDebt() <= borrowCap, Creditor__BorrowCapExceeded());

        uint256 pledgedColAmount = IAccount(msg.sender).marginPerCreditor(colAsset, address(this));
        uint256 debtAfterBorrow = _currentDebt(msg.sender) + assets;
        _validateCollateralization(msg.sender, colAsset, pledgedColAmount, debtAfterBorrow, ltv);

        uint256 latestBorrowIndex = _accrueInterest();
        uint256 sDebt = InterestMath.toScaledDebt(assets, latestBorrowIndex);

        scaledDebt[msg.sender] += sDebt;
        totalScaledDebt += sDebt;

        IERC20(asset()).safeTransfer(msg.sender, assets);
        _updateBorrowRate();
    }

    function repay(uint256 assets) external onlyAccount {
        _reduceDebt(msg.sender, assets, _accrueInterest());
        IERC20(asset()).safeTransferFrom(msg.sender, address(this), assets);
        _updateBorrowRate();
    }

    /// @notice Permissionless, full (non-partial) liquidation of an account at or beyond the liquidation threshold.
    /// @dev Total bonus is `debt * liquidationBonus`. The EVM collateral is bought by the liquidator at oracle value:
    /// first it repays debt, then any value left over pays the bonus in collateral. Whatever debt and bonus the EVM
    /// side can't cover is owed from HlCore USDC and the loan is marked in liquidation until `bridgeLiquidationFunds`
    /// + `settleLiquidation` complete it. The pool is always repaid before any bonus, so if total collateral can't
    /// fund the full bonus, the bonus shrinks. DEX slippage on the sale is the liquidator's.
    function liquidate(address borrower, address colAsset) external {
        require(
            IAccountFactory(REGISTRY.accountFactory()).accountToUser(borrower) != address(0), Creditor__InvalidAccount()
        );
        require(liquidations[borrower].liquidator == address(0), Creditor__InLiquidation());

        uint256 index = _accrueInterest();
        uint256 debt = InterestMath.toActualDebt(scaledDebt[borrower], index);

        IOracle oracle = IOracle(REGISTRY.oracle());
        uint256 pledged = IAccount(borrower).marginPerCreditor(colAsset, address(this));
        (uint256 evmValue, int256 coreNet, uint256 colValue) = _colValues(oracle, borrower, colAsset, pledged);

        uint256 repayNow;
        uint256 evmBonus;
        uint256 coreBonus;
        {
            (uint256 debtPrice, uint256 debtUnit) = oracle.getPriceAndUnit(asset());
            require(
                LiqMath.isLiquidatable(colValue, LiqMath.debtValue(debt, debtPrice, debtUnit), liquidationThreshold),
                Creditor__NotLiquidatable()
            );

            // EVM value in debt-asset units funds debt first, then the bonus
            uint256 evmUsdc = Math.mulDiv(evmValue, debtUnit, debtPrice);
            uint256 totalBonus = Math.mulDiv(debt, liquidationBonus, LiqMath.BPS);
            repayNow = Math.min(evmUsdc, debt);
            evmBonus = Math.min(evmUsdc - repayNow, totalBonus);
            coreBonus = totalBonus - evmBonus;
        }
        uint256 debtLeft = debt - repayNow;

        // The pool must end up whole: the remaining debt has to be covered by Core USDC
        require(
            debtLeft == 0 || (coreNet > 0 && uint256(coreNet) >= debtLeft), Creditor__InsufficientLiquidationFunds()
        );

        if (repayNow > 0) {
            uint256 seizeAmount = _getSeizeAmount(oracle, colAsset, repayNow + evmBonus, pledged);

            _reduceDebt(borrower, repayNow, index);
            IERC20(asset()).safeTransferFrom(msg.sender, address(this), repayNow);
            IAccount(borrower).seizeCol(colAsset, msg.sender, seizeAmount);
        }

        if (debtLeft > 0 || coreBonus > 0) {
            liquidations[borrower] = Liquidation({liquidator: msg.sender, bridged: false, bonus: coreBonus});
            emit LiquidationStarted(borrower, msg.sender, debtLeft);
        }
        _updateBorrowRate();
    }

    /// @notice Bridges the liquidated account's Core spot USDC to HyperEVM. Permissionless.
    /// @dev Bridging is async, so call `settleLiquidation` once the USDC has landed. Perp->spot moves are offchain.
    function bridgeLiquidationFunds(address borrower) external {
        Liquidation memory liq = liquidations[borrower];
        require(liq.liquidator != address(0), Creditor__NotInLiquidation());

        uint256 needed = _currentDebt(borrower) + liq.bonus;
        uint256 held = IERC20(asset()).balanceOf(borrower);
        require(held < needed, Creditor__NothingToBridge());

        (uint256 spotUsdc,) = IAccount(borrower).getHlCoreBalances();
        uint256 amount = Math.min(spotUsdc, needed - held);
        require(amount > 0, Creditor__NothingToBridge());

        liquidations[borrower].bridged = true;
        IAccount(borrower).bridgeUsdcToEvm(amount);
    }

    /// @notice Repays the pool in full and pays the liquidator's bonus from the bridged USDC. Permissionless.
    /// @dev Reverts unless the account holds enough USDC to repay the whole debt, so the pool is never short-paid.
    function settleLiquidation(address borrower) external {
        Liquidation memory liq = liquidations[borrower];
        require(liq.liquidator != address(0), Creditor__NotInLiquidation());

        uint256 index = _accrueInterest();
        uint256 debt = InterestMath.toActualDebt(scaledDebt[borrower], index);
        uint256 held = IERC20(asset()).balanceOf(borrower);
        require(held >= debt, Creditor__InsufficientLiquidationFunds());

        // Settling early would forfeit the bonus, so require Core USDC to have been bridged (or no need to)
        require(liq.bridged || held >= debt + liq.bonus, Creditor__InsufficientLiquidationFunds());

        uint256 bonus = Math.min(liq.bonus, held - debt);
        delete liquidations[borrower];

        if (debt > 0) {
            _reduceDebt(borrower, debt, index);
            IAccount(borrower).sendUsdc(address(this), debt);
        }
        if (bonus > 0) IAccount(borrower).sendUsdc(liq.liquidator, bonus);

        _updateBorrowRate();
        emit LiquidationSettled(borrower, liq.liquidator, debt, bonus);
    }

    /// @dev Utilization changes with every deposit, so accrue at the old rate first and then re-price.
    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override {
        _accrueInterest();
        super._deposit(caller, receiver, assets, shares);
        _updateBorrowRate();
    }

    function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
        internal
        override
    {
        _accrueInterest();
        super._withdraw(caller, receiver, owner, assets, shares);
        _updateBorrowRate();
    }

    function _reduceDebt(address borrower, uint256 assets, uint256 latestBorrowIndex) private {
        uint256 actualDebt = InterestMath.toActualDebt(scaledDebt[borrower], latestBorrowIndex);
        require(assets <= actualDebt && assets != 0, Creditor__InvalidRepayment());

        uint256 scaledRepayment = InterestMath.scaledDebtReduction(assets, latestBorrowIndex);
        scaledDebt[borrower] -= scaledRepayment;
        totalScaledDebt -= scaledRepayment;
    }

    function _accrueInterest() private returns (uint256) {
        uint40 time = uint40(block.timestamp);
        uint256 latestBorrowIndex = _currentBorrowIndex();

        marketState.currentBorrowIndex = latestBorrowIndex;
        marketState.lastUpdatedTimestamp = time;
        return latestBorrowIndex;
    }

    function _updateBorrowRate() private {
        uint256 currentUtilization = utilization();
        marketState.currentBorrowRate = interestRateStrategy.calculateBorrowRate(currentUtilization);
    }

    function asset() public view override(ERC4626Upgradeable, ICreditor) returns (address) {
        return super.asset();
    }

    function availableAssets() public view returns (uint256) {
        return IERC20(asset()).balanceOf(address(this));
    }

    function totalDebt() public view returns (uint256) {
        return InterestMath.toActualDebt(totalScaledDebt, _currentBorrowIndex());
    }

    function totalAssets() public view override returns (uint256) {
        return availableAssets() + totalDebt();
    }

    function utilization() public view returns (uint256) {
        uint256 debt = totalDebt();
        uint256 assets = totalAssets();
        if (assets == 0) return 0;
        return InterestMath.rayDiv(debt, assets);
    }

    function maxDeposit(address) public view override returns (uint256) {
        uint256 assets = totalAssets();
        /// @dev `assets` can exceed `_depositCap` when interest is repaid
        return assets >= depositCap ? 0 : depositCap - assets;
    }

    function maxMint(address receiver) public view override returns (uint256) {
        return previewDeposit(maxDeposit(receiver));
    }

    function maxWithdraw(address owner) public view override returns (uint256) {
        uint256 owedAssets = previewRedeem(balanceOf(owner));
        uint256 withdrawableAssets = availableAssets();
        return owedAssets >= withdrawableAssets ? withdrawableAssets : owedAssets;
    }

    function maxRedeem(address owner) public view override returns (uint256) {
        uint256 liquidShares = convertToShares(availableAssets());
        uint256 ownerShares = balanceOf(owner);
        return ownerShares >= liquidShares ? liquidShares : ownerShares;
    }

    function currentDebt(address borrower) external view override returns (uint256) {
        return _currentDebt(borrower);
    }

    function validateWithdrawal(address colAsset, uint256 remainingColAmount, uint256 debtAmount)
        external
        view
        onlyAccount
    {
        require(liquidations[msg.sender].liquidator == address(0), Creditor__InLiquidation());
        _validateCollateralization(msg.sender, colAsset, remainingColAmount, debtAmount, liquidationThreshold);
    }

    /// @dev Collateral worth `usdcValue` of debt asset at oracle prices, capped at what is pledged.
    function _getSeizeAmount(IOracle oracle, address colAsset, uint256 usdcValue, uint256 pledged)
        private
        view
        returns (uint256)
    {
        (uint256 debtPrice, uint256 debtUnit) = oracle.getPriceAndUnit(asset());
        (uint256 colPrice, uint256 colUnit) = oracle.getPriceAndUnit(colAsset);
        uint256 seizeValue = Math.mulDiv(usdcValue, debtPrice, debtUnit, Math.Rounding.Ceil);
        return Math.min(pledged, LiqMath.collateralToSeizeAmount(seizeValue, colPrice, colUnit));
    }

    function _currentBorrowIndex() private view returns (uint256) {
        MarketState memory market = marketState;
        uint40 elapsed = uint40(block.timestamp) - market.lastUpdatedTimestamp;
        return InterestMath.normalizedBorrowIndex(market.currentBorrowIndex, market.currentBorrowRate, elapsed);
    }

    function _colValues(IOracle oracle, address borrower, address colAsset, uint256 colAmount)
        private
        view
        returns (uint256, int256, uint256)
    {
        (uint256 colPrice, uint256 colUnit) = oracle.getPriceAndUnit(colAsset);
        uint256 evmValue = LiqMath.collateralValue(colAmount, colPrice, colUnit);
        (uint256 spotUsdc, int256 perpEquityUsdc) = IAccount(borrower).getHlCoreBalances();
        int256 coreNetValue = int256(spotUsdc) + perpEquityUsdc;
        uint256 totalValue;

        if (coreNetValue >= 0) {
            totalValue = evmValue + uint256(coreNetValue) * CORE_USDC_VALUE_SCALE;
        } else {
            uint256 deficit = uint256(-coreNetValue) * CORE_USDC_VALUE_SCALE;
            totalValue = deficit >= evmValue ? 0 : evmValue - deficit;
        }
        return (evmValue, coreNetValue, totalValue);
    }

    function _validateCollateralization(
        address borrower,
        address colAsset,
        uint256 pledgedColAmount,
        uint256 debtAmount,
        uint256 maxLtv
    ) private view {
        IOracle oracle = IOracle(REGISTRY.oracle());
        (,, uint256 colValue) = _colValues(oracle, borrower, colAsset, pledgedColAmount);
        (uint256 debtPrice, uint256 debtUnit) = oracle.getPriceAndUnit(asset());
        uint256 debtValue = LiqMath.debtValue(debtAmount, debtPrice, debtUnit);

        require(LiqMath.isBorrowAllowed(colValue, debtValue, maxLtv), Creditor__InsufficientColValue());
    }

    function _currentDebt(address borrower) private view returns (uint256) {
        return InterestMath.toActualDebt(scaledDebt[borrower], _currentBorrowIndex());
    }

    function setInterestRateStrategy(address newStrategy) external onlyOwner {
        interestRateStrategy = IInterestRateStrategy(newStrategy);
    }

    modifier onlyAccount() {
        require(
            IAccountFactory(REGISTRY.accountFactory()).accountToUser(msg.sender) != address(0),
            Creditor__InvalidAccount()
        );
        _;
    }
}
