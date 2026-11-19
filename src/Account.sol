// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";

import {IAccount} from "src/interfaces/IAccount.sol";

contract Account is IAccount, Initializable, OwnableUpgradeable {
    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address owner) external initializer {
        __Ownable_init(owner);
    }

    function deposit(address colAsset, uint256 amount) external {}

    function withdraw(address colAsset, address amount) external {}

    function supply(address debtAsset, uint256 amount) external {}

    function borrow(address debtAsset, uint256 borrowAmount, uint256 marginAmount) external {}

    function repay(address debtAsset, uint256 repayAmount) external {}

    function depositBorrow(
        address colAsset,
        address debtAsset,
        uint256 colAmount,
        uint256 borrowAmount,
        uint256 marginAmount
    ) external {}

    function repayWithdraw(
        address colAsset,
        address debtAsset,
        uint256 colAmount,
        uint256 repayAmount,
        uint256 marginAmount
    ) external {}
}
