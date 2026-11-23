// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {ERC4626Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC4626Upgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IAddressRegistry} from "src/interfaces/IAddressRegistry.sol";

contract Creditor is ERC4626Upgradeable, OwnableUpgradeable {
    using SafeERC20 for IERC20;

    error Creditor__ZA();
    error Creditor__DepositCapExceeded();
    error Creditor__BorrowCapExceeded();

    IAddressRegistry public immutable REGISTRY;

    uint256 public totalBorrowed;

    uint256 _borrowCap;
    uint256 _depositCap;
    uint128 _liquidationBonus;
    uint128 _liquidationThreshold;
    uint128 _ltv;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor(address addressRegistry) {
        require(addressRegistry != address(0), Creditor__ZA());
        _disableInitializers();
        REGISTRY = IAddressRegistry(addressRegistry);
    }

    function initialize(
        string calldata name,
        string calldata symbol,
        address asset,
        address owner,
        uint256 borrowCap,
        uint256 depositCap,
        uint128 liquidationBonus,
        uint128 liquidationThreshold,
        uint128 ltv
    ) external initializer {
        require(owner != address(0), Creditor__ZA());
        __Ownable_init(owner);
        __ERC4626_init(IERC20(asset));
        __ERC20_init(name, symbol);
        _borrowCap = borrowCap;
        _depositCap = depositCap;
        _liquidationBonus = liquidationBonus;
        _liquidationThreshold = liquidationThreshold;
        _ltv = ltv;
    }

    function borrow(uint256 assets) external {
        require(totalBorrowed + assets <= _borrowCap, Creditor__BorrowCapExceeded());

        IERC20(asset()).safeTransfer(msg.sender, assets);

        // TODO - Am gonna need some kind of interest rate accrual mechanism for each loan
    }

    function availableAssets() public view returns (uint256) {
        return IERC20(asset()).balanceOf(address(this));
    }

    function totalAssets() public view override returns (uint256) {
        return IERC20(asset()).balanceOf(address(this)) + totalBorrowed;
    }

    function maxDeposit(address) public view override returns (uint256) {
        return _depositCap - totalAssets();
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
