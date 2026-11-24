// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {ERC4626Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC4626Upgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {InterestMath} from "src/libraries/InterestMath.sol";

import {IAccountFactory} from "src/interfaces/IAccountFactory.sol";
import {IInterestRateStrategy} from "src/interfaces/IInterestRateStrategy.sol";
import {IAddressRegistry} from "src/interfaces/IAddressRegistry.sol";
import {ICreditor} from "src/interfaces/ICreditor.sol";

contract Creditor is ICreditor, ERC4626Upgradeable, OwnableUpgradeable {
    using SafeERC20 for IERC20;

    struct InitParams {
        string name;
        string symbol;
        address asset;
        address owner;
        uint256 borrowCap;
        uint256 depositCap;
        uint128 liquidationBonus;
        uint128 liquidationThreshold;
        uint128 ltv;
        address interestRateStrategy;
    }

    struct MarketInterest {
        uint256 currentBorrowIndex;
        uint256 currentBorrowRate;
        uint40 lastUpdatedTimestamp;
    }

    error Creditor__ZA();
    error Creditor__DepositCapExceeded();
    error Creditor__BorrowCapExceeded();
    error Creditor__AvailableAssetsExceeded();
    error Creditor__InvalidAccount();
    error Creditor__InvalidRepayment();

    IAddressRegistry public immutable REGISTRY;

    MarketInterest public market;
    uint256 public totalScaledDebt;
    IInterestRateStrategy public interestRateStrategy;

    mapping(address borrower => uint256) public scaledDebt;

    uint256 _borrowCap;
    uint256 _depositCap;
    uint128 _liquidationBonus;
    uint128 _liquidationThreshold;
    uint128 _ltv;

    modifier onlyAccount() {
        _onlyAccounts();
        _;
    }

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
        _borrowCap = params.borrowCap;
        _depositCap = params.depositCap;
        _liquidationBonus = params.liquidationBonus;
        _liquidationThreshold = params.liquidationThreshold;
        _ltv = params.ltv;
    }

    function borrow(uint256 assets) external onlyAccount {
        require(assets <= availableAssets(), Creditor__AvailableAssetsExceeded());
        require(assets + totalDebt() <= _borrowCap, Creditor__BorrowCapExceeded());

        uint256 latestBorrowIndex = _accrueInterest();
        uint256 sDebt = InterestMath.toScaledDebt(assets, latestBorrowIndex);

        scaledDebt[msg.sender] += sDebt;
        totalScaledDebt += sDebt;

        IERC20(asset()).safeTransfer(msg.sender, assets);
        _updateBorrowRate();
    }

    function repay(uint256 assets) external onlyAccount {
        uint256 latestBorrowIndex = _accrueInterest();
        uint256 sDebt = scaledDebt[msg.sender];
        uint256 actualDebt = InterestMath.toActualDebt(sDebt, latestBorrowIndex);

        require(assets <= actualDebt && assets != 0, Creditor__InvalidRepayment());

        uint256 scaledRepayment = InterestMath.rayDiv(assets, latestBorrowIndex);

        scaledDebt[msg.sender] -= scaledRepayment;
        totalScaledDebt -= scaledRepayment;

        IERC20(asset()).safeTransferFrom(msg.sender, address(this), assets);
        _updateBorrowRate();
    }

    function _accrueInterest() private returns (uint256) {
        MarketInterest memory mi = market;
        uint40 time = uint40(block.timestamp);
        uint40 elapsed = time - mi.lastUpdatedTimestamp;

        market.currentBorrowIndex =
            InterestMath.normalizedBorrowIndex(mi.currentBorrowIndex, mi.currentBorrowRate, elapsed);
        market.lastUpdatedTimestamp = time;

        return market.currentBorrowIndex;
    }

    function _onlyAccounts() private view {
        require(
            IAccountFactory(REGISTRY.accountFactory()).accountToUser(msg.sender) != address(0),
            Creditor__InvalidAccount()
        );
    }

    function setInterestRateStrategy(address newStrategy) external onlyOwner {
        interestRateStrategy = IInterestRateStrategy(newStrategy);
    }

    function _updateBorrowRate() private {
        uint256 currentUtilization = utilization();
        market.currentBorrowRate = interestRateStrategy.calculateBorrowRate(currentUtilization);
    }

    function availableAssets() public view returns (uint256) {
        return IERC20(asset()).balanceOf(address(this));
    }

    function totalDebt() public view returns (uint256) {
        MarketInterest memory mi = market;
        uint40 time = uint40(block.timestamp);
        uint40 elapsed = time - mi.lastUpdatedTimestamp;
        uint256 currentIndex = InterestMath.normalizedBorrowIndex(mi.currentBorrowIndex, mi.currentBorrowRate, elapsed);
        return InterestMath.toActualDebt(totalScaledDebt, currentIndex);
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
        return assets >= _depositCap ? 0 : _depositCap - assets;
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
        return previewRedeem(maxWithdraw(owner));
    }
}
