// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {TestTHOR} from "../contracts/TestTHOR.sol";
import {TestTokenFaucet} from "../contracts/TestTokenFaucet.sol";
import {TestUSDC} from "../contracts/TestUSDC.sol";
import {TestUTHOR} from "../contracts/TestUTHOR.sol";
import {TestVTHOR} from "../contracts/TestVTHOR.sol";
import {TestYTHOR} from "../contracts/TestYTHOR.sol";

contract TestTokenFaucetTest is Test {
    TestTHOR thor;
    TestUSDC usdc;
    TestYTHOR yThor;
    TestUTHOR uThor;
    TestVTHOR vThor;
    TestTokenFaucet faucet;
    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function setUp() public {
        thor = new TestTHOR();
        usdc = new TestUSDC();
        yThor = new TestYTHOR(IERC20(address(thor)), IERC20(address(usdc)));
        uThor = new TestUTHOR(IERC20(address(thor)), IERC20(address(usdc)));
        vThor = new TestVTHOR(IERC20(address(thor)));
        faucet = _faucet(yThor);
        thor.mint(address(faucet), 10_000e18);
        usdc.mint(address(faucet), 1_000e6);
    }

    function _faucet(IERC4626 yThor_) private returns (TestTokenFaucet) {
        return new TestTokenFaucet(
            address(this),
            IERC20(address(thor)),
            yThor_,
            uThor,
            vThor,
            IERC20(address(usdc)),
            [uint256(1000e18), 1000e18, 500e18, 500e18, 100e6],
            0,
            0
        );
    }

    function _claimYThor(address user) private {
        uint8 selection = uint8(1) << faucet.YTHOR();
        vm.prank(user);
        faucet.claim(selection);
    }

    function test_yThorClaimDepositsTheFaucetsThorForTheClaimer() public {
        _claimYThor(alice);
        assertEq(yThor.balanceOf(alice), 1000e18);
        assertEq(yThor.balanceOf(address(faucet)), 0);
        assertEq(thor.balanceOf(address(faucet)), 9000e18);
        assertEq(thor.balanceOf(address(yThor)), 1000e18);
    }

    function test_yThorRewardsGoOnlyToClaimers() public {
        _claimYThor(alice);
        _claimYThor(bob);
        usdc.mint(address(this), 50e6);
        usdc.approve(address(yThor), 50e6);
        yThor.addRewards(50e6);
        assertEq(yThor.claimable(alice), 25e6);
        assertEq(yThor.claimable(bob), 25e6);
        assertEq(yThor.claimable(address(faucet)), 0);
    }

    function test_rejectsAYThorVaultOverAnotherAsset() public {
        TestYTHOR overUsdc = new TestYTHOR(IERC20(address(usdc)), IERC20(address(usdc)));
        vm.expectRevert("Vault asset is not THOR");
        _faucet(overUsdc);
    }
}
