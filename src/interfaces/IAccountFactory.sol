// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

interface IAccountFactory {
    function accountToUser(address account) external view returns (address);
    function setAccountToUser(address newUser) external;
}
