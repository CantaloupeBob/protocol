// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

interface IAccount {
    function initialize(address owner) external;

    // Can happen when
    // 1: User has no loan. The supplied collateral could then be borrowed against in a seperate TX
    // 2: User has a long. Increases the collateral on an existing position
    function deposit(address colAsset, uint256 amount) external;
    // Can happen when
    // 1: User has a loan. Can withdraw collateral from an existing loan as long as it does NOT
    // put the loan into instant liquidation
    function withdraw(address colAsset, address amount) external;

    // Can happen when
    // 1: User wants to earn interest on an asset that can then be borrowed by others
    function supply(address debtAsset, uint256 amount) external;

    // Can happen when
    // 1: User wants to borrow an available assert
    // The user MUST have enough existing collateral to support the loan
    function borrow(address debtAsset, uint256 borrowAmount, uint256 marginAmount) external;

    // Can happen when
    // 1: User wants to repay debt on an existing position
    // 2: The user MUST have outstanding debt and it must be for their
    // own loan
    function repay(address debtAsset, uint256 repayAmount) external;

    // Can happen when
    // 1: User wants to take out a long in 1 tx
    function depositBorrow(
        address colAsset,
        address debtAsset,
        uint256 colAmount,
        uint256 borrowAmount,
        uint256 marginAmount
    ) external;

    // Can happen when
    // 1: User wants to repay and withdraw in 1 tx
    function repayWithdraw(
        address colAsset,
        address debtAsset,
        uint256 colAmount,
        uint256 repayAmount,
        uint256 marginAmount
    ) external;

    // function increaseCoreMargin()

    // function decreaseCoreMargin()
}
