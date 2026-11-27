// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Test, console} from "forge-std/Test.sol";
import {Vm} from "forge-std/Test.sol";
import {DeployScript} from "script/DeployScript.s.sol";

import {CoreSimulatorLib} from "@hyper-evm-lib/test/simulation/CoreSimulatorLib.sol";
import {HyperCore} from "@hyper-evm-lib/test/simulation/HyperCore.sol";
import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";

import {WHYPE, USDC} from "src/Constants.sol";
import {AccountFactory} from "src/AccountFactory.sol";
import {Account} from "src/Account.sol";
import {Oracle} from "src/Oracle.sol";
import {Creditor} from "src/Creditor.sol";
import {InterestRateStrategy} from "src/InterestRateStrategy.sol";
import {AddressRegistry} from "src/AddressRegistry.sol";

import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract BaseTest is Test, DeployScript {
    using SafeERC20 for IERC20;

    HyperCore hlCore;
    AddressRegistry addressRegistry;
    AccountFactory accountFactory;
    Oracle oracle;
    InterestRateStrategy interestRateStrategy;
    Creditor creditor;

    function setUp() public virtual {
        // Sunday nov 8th, 4:49 pm - 2026
        uint256 forkBlock = 50756957;
        vm.createSelectFork(vm.rpcUrl("hyperevm"), forkBlock);

        hlCore = CoreSimulatorLib.init();

        this.deployProtocol(false);

        addressRegistry = AddressRegistry(core.addressRegistry);
        accountFactory = AccountFactory(core.accountFactory);
        oracle = Oracle(core.oracle);
        interestRateStrategy = InterestRateStrategy(core.interestRateStrategy);
        creditor = Creditor(core.creditor);

        _fundCreditor();
        _setOraclePrice(USDC, 1e8);
        _setOraclePrice(WHYPE, 100e8);
    }

    function _createAccount(Vm.Wallet memory wallet) internal returns (address) {
        vm.prank(wallet.addr);
        address accountAddr = accountFactory.createAccount();
        return accountAddr;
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

    function _fundCreditor() private {
        uint256 creditorBal = 1_000_000e6;
        _increaseBal(USDC, address(creditor), creditorBal);
    }

    function _setOraclePrice(address token, int256 price) internal {
        require(address(oracle).code.length != 0, "Oracle.sol not deployed");
        (address priceFeed,) = oracle.tokenToFeed(token);
        uint80 roundId = uint80(1);
        int256 answer = price;
        uint256 staretdAt = block.timestamp;
        uint256 updatedAt = block.timestamp;
        uint80 answeredInRound = uint80(1);
        vm.mockCall(
            priceFeed,
            AggregatorV3Interface.latestRoundData.selector,
            abi.encode(roundId, answer, staretdAt, updatedAt, answeredInRound)
        );
    }
}
