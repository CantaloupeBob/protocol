// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Test.sol";
import {DeployScript} from "script/DeployScript.s.sol";

import {AccountFactory} from "src/AccountFactory.sol";

import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract BaseTest is Test, DeployScript {
    using SafeERC20 for IERC20;

    AccountFactory af;

    function setUp() external {
        // Sunday nov 8th, 4:49 pm - 2026
        uint256 forkBlock = 50756957;
        vm.createSelectFork(vm.rpcUrl("hyperevm"), forkBlock);

        this.deployAccountFactory(false);

        af = AccountFactory(core.accountFactoryProxy);
    }

    function _increaseBal(address token, address who, uint256 amount) internal {
        uint256 balance = IERC20(token).balanceOf(who);
        deal(token, who, balance + amount);
    }

    function _decreaseBal(address token, address who, uint256 amount) internal {
        uint256 balance = IERC20(token).balanceOf(who);
        deal(token, who, balance - amount);
    }

    function _increaseEtherBal(address _who, uint256 _amount) internal {
        vm.deal(_who, _who.balance + _amount);
    }

    function _decreaseEtherBal(address _who, uint256 _amount) internal {
        vm.deal(_who, _who.balance - _amount);
    }
}
