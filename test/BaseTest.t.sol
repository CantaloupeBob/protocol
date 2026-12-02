// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Test, console} from "forge-std/Test.sol";
import {Vm} from "forge-std/Test.sol";
import {DeployScript} from "script/DeployScript.s.sol";

import {CoreSimulatorLib} from "@hyper-evm-lib/test/simulation/CoreSimulatorLib.sol";
import {HyperCore} from "@hyper-evm-lib/test/simulation/HyperCore.sol";
import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import {HLConstants} from "@hyper-evm-lib/src/common/HLConstants.sol";
import {PrecompileLib} from "@hyper-evm-lib/src/PrecompileLib.sol";

import {AccountFactory} from "src/AccountFactory.sol";
import {Account} from "src/Account.sol";
import {Oracle} from "src/Oracle.sol";
import {IOracle} from "src/interfaces/IOracle.sol";
import {WHYPE as MAINNET_WHYPE, TESTNET_BTC_PERP_INDEX} from "src/Constants.sol";
import {Creditor} from "src/Creditor.sol";
import {InterestRateStrategy} from "src/InterestRateStrategy.sol";
import {AddressRegistry} from "src/AddressRegistry.sol";

import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

contract BaseTest is Test, DeployScript {
    using SafeERC20 for IERC20;

    HyperCore hlCore;
    AddressRegistry addressRegistry;
    AccountFactory accountFactory;
    IOracle oracle;
    InterestRateStrategy interestRateStrategy;
    Creditor creditor;

    bool internal isTestnet;
    address internal USDC;
    address internal COLLATERAL;

    function setUp() public virtual {
        isTestnet = vm.envOr("TESTNET", false);
        if (isTestnet) {
            uint256 testnetBlock = 71133586;
            vm.createSelectFork(vm.rpcUrl("hyperevm_testnet"), testnetBlock);
            require(block.chainid == 998, "TESTNET fork must be chain id 998");
        } else {
            // Sunday nov 8th, 4:49 pm - 2026
            uint256 forkBlock = 50756957;
            vm.createSelectFork(vm.rpcUrl("hyperevm"), forkBlock);
        }

        hlCore = CoreSimulatorLib.init();

        USDC = HLConstants.usdc();

        this.deployProtocol(false);
        // Testnet collateral is the MockBTC deployed by the script
        COLLATERAL = isTestnet ? core.mockBtc : MAINNET_WHYPE;

        addressRegistry = AddressRegistry(core.addressRegistry);
        accountFactory = AccountFactory(core.accountFactory);
        oracle = IOracle(core.oracle);
        interestRateStrategy = InterestRateStrategy(core.interestRateStrategy);
        creditor = Creditor(core.creditor);

        _fundCreditor();
        _setOraclePrice(USDC, 1e8);
        _setOraclePrice(COLLATERAL, 100e8);
    }

    /// @dev Scales a collateral amount written with 18 decimals to the collateral token's decimals.
    function _col(uint256 amount18) internal view returns (uint256) {
        return amount18 / 10 ** (18 - IERC20Metadata(COLLATERAL).decimals());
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
        require(address(oracle).code.length != 0, "Oracle not deployed");
        if (isTestnet) {
            _setPerpOraclePrice(token, price);
            return;
        }
        (address priceFeed,) = Oracle(address(oracle)).tokenToFeed(token);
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

    /// @dev `price` has 8 decimals. USDC is pegged to $1 by PerpOracle, so only the collateral perp is mocked.
    function _setPerpOraclePrice(address token, int256 price) private {
        if (token != COLLATERAL) return;
        // Perp oracle prices have 6 - szDecimals decimals
        uint8 szDecimals = PrecompileLib.perpAssetInfo(TESTNET_BTC_PERP_INDEX).szDecimals;
        uint64 rawPx = uint64(uint256(price) / 100 / 10 ** szDecimals);
        vm.mockCall(HLConstants.ORACLE_PX_PRECOMPILE_ADDRESS, abi.encode(TESTNET_BTC_PERP_INDEX), abi.encode(rawPx));
    }
}
