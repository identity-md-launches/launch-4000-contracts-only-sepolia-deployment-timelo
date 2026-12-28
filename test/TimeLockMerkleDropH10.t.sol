// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH10} from "../src/TimeLockMerkleDropH10.sol";
import {TreeDrop} from "./utils/TreeDrop.sol";

contract TimeLockMerkleDropH10Test is TreeDrop {
    uint64 private constant OPEN = 1_798_686_000;
    uint64 private constant CLOSE = 1_798_772_400;
    bytes32 private constant ROOT = 0xf4ebe276429b348f4b2eb4e5d3b7d809c5155843057b693f377181bce875988e;
    uint256 private constant MEMBERS = 8;

    /// @dev The contract exactly as it launches, with the campaign's root.
    TimeLockMerkleDropH10 private shipped;
    /// @dev The same runtime code with only the root swapped for the eight-leaf test tree's.
    TimeLockMerkleDropH10 private drop;
    bytes32[] private emptyProof;
    bytes32[] private leaves;
    bytes32 private treeRoot;
    address private alice;
    address private bob;
    address private mallory;

    function setUp() public {
        shipped = new TimeLockMerkleDropH10();
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        mallory = makeAddr("mallory");
        leaves.push(_leaf(0, alice));
        leaves.push(_leaf(1, bob));
        for (uint256 i = 2; i < MEMBERS; ++i) {
            leaves.push(_leaf(i, address(uint160(0x1000 + i))));
        }
        treeRoot = _rootOf(leaves);
        drop = _deployWithRoot(treeRoot);
    }

    function testLaunchParameters() public view {
        assertEq(shipped.DROP_HOUR(), 10);
        assertEq(shipped.UNLOCK_AT(), OPEN);
        assertEq(shipped.EXPIRES_AT(), CLOSE);
        assertEq(shipped.EXPIRES_AT() - shipped.UNLOCK_AT(), 1 days);
        assertEq(shipped.MERKLE_ROOT(), ROOT);
        assertEq(shipped.owner(), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
        assertEq(shipped.symbol(), "TLMD10");
        assertEq(shipped.totalSupply(), 0);
        _assertUnused(shipped, 0);
    }

    function testTreeInstanceDiffersFromShippedCodeOnlyInTheRoot() public view {
        assertEq(address(drop).code.length, address(shipped).code.length);
        assertTrue(keccak256(address(drop).code) != keccak256(address(shipped).code));
        assertEq(drop.MERKLE_ROOT(), treeRoot);
        assertEq(drop.DROP_HOUR(), shipped.DROP_HOUR());
        assertEq(drop.UNLOCK_AT(), shipped.UNLOCK_AT());
        assertEq(drop.EXPIRES_AT(), shipped.EXPIRES_AT());
        assertEq(drop.owner(), shipped.owner());
        for (uint256 i; i < MEMBERS; ++i) {
            assertTrue(drop.verifyLeaf(leaves[i], _proofOf(leaves, i)));
            assertFalse(shipped.verifyLeaf(leaves[i], _proofOf(leaves, i)));
        }
    }

    function testDeploymentDoesNotDependOnTime() public {
        uint64[5] memory times = [uint64(0), OPEN, CLOSE - 1, CLOSE, type(uint64).max];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            TimeLockMerkleDropH10 deployed = new TimeLockMerkleDropH10();
            assertEq(deployed.owner(), shipped.owner());
            assertEq(deployed.isWindowOpen(), times[i] >= OPEN && times[i] < CLOSE);
        }
    }

    function testOneSecondBeforeOpeningRejectsEvenValidProof() public {
        bytes32[] memory proof = _proofOf(leaves, 0);
        vm.warp(OPEN - 1);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(leaves[0], proof));
        vm.prank(alice);
        vm.expectRevert(TimeLockMerkleDropH10.NotYetUnlocked.selector);
        drop.claim(0, leaves[0], proof);
        vm.expectRevert(TimeLockMerkleDropH10.NotYetUnlocked.selector);
        drop.claim(0, bytes32(0), emptyProof);
        _assertUnused(drop, 0);

        // The time lock is reported ahead of the proof on the shipped root too.
        assertFalse(shipped.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH10.NotYetUnlocked.selector);
        shipped.claim(0, ROOT, emptyProof);
        vm.expectRevert(TimeLockMerkleDropH10.NotYetUnlocked.selector);
        shipped.claim(0, leaves[0], proof);
        _assertUnused(shipped, 0);
    }

    function testClaimExactlyAtOpeningEmitsRecordAndLeavesEthUntouched() public {
        bytes32[] memory proof = _proofOf(leaves, 0);
        vm.deal(address(drop), 1 ether);
        vm.warp(OPEN);
        assertTrue(drop.isWindowOpen());
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH10.DropClaimed(10, 0, alice, leaves[0], OPEN);
        vm.prank(alice);
        drop.claim(0, leaves[0], proof);
        _assertClaim(0, alice, leaves[0], OPEN);
        assertEq(address(drop).balance, 1 ether);
        assertEq(drop.totalSupply(), 0);
    }

    function testLastSecondSucceedsAndExpiryTakesPriorityOverDuplicateAndProof() public {
        vm.warp(CLOSE - 1);
        assertTrue(drop.isWindowOpen());
        vm.prank(alice);
        drop.claim(0, leaves[0], _proofOf(leaves, 0));
        _assertClaim(0, alice, leaves[0], CLOSE - 1);

        vm.warp(CLOSE);
        assertFalse(drop.isWindowOpen());
        bytes32[] memory proof = _proofOf(leaves, 1);
        assertTrue(drop.verifyLeaf(leaves[1], proof));
        vm.startPrank(bob);
        vm.expectRevert(TimeLockMerkleDropH10.DropExpired.selector);
        drop.claim(1, leaves[1], proof);
        vm.expectRevert(TimeLockMerkleDropH10.DropExpired.selector);
        drop.claim(0, bytes32(0), emptyProof);
        vm.stopPrank();
        _assertUnused(drop, 1);
        _assertClaim(0, alice, leaves[0], CLOSE - 1);

        vm.expectRevert(TimeLockMerkleDropH10.DropExpired.selector);
        shipped.claim(0, ROOT, emptyProof);
        _assertUnused(shipped, 0);
    }

    function testDuplicateCannotReplaceClaimEvenFromDifferentSender() public {
        bytes32[] memory proof = _proofOf(leaves, 3);
        vm.warp(OPEN);
        vm.prank(alice);
        drop.claim(3, leaves[3], proof);

        vm.warp(OPEN + 1);
        vm.startPrank(bob);
        vm.expectRevert(TimeLockMerkleDropH10.AlreadyClaimed.selector);
        drop.claim(3, leaves[3], proof);
        vm.expectRevert(TimeLockMerkleDropH10.AlreadyClaimed.selector);
        drop.claim(3, leaves[1], _proofOf(leaves, 1));
        vm.expectRevert(TimeLockMerkleDropH10.AlreadyClaimed.selector);
        drop.claim(3, bytes32(0), emptyProof);
        vm.stopPrank();
        _assertClaim(3, alice, leaves[3], OPEN);
    }

    function testInvalidPathDoesNotConsumeIndex() public {
        vm.warp(OPEN);
        bytes32[] memory proof = _proofOf(leaves, 2);

        bytes32[] memory tampered = _proofOf(leaves, 2);
        tampered[1] = keccak256("wrong sibling");
        bytes32[] memory truncated = new bytes32[](proof.length - 1);
        bytes32[] memory extended = new bytes32[](proof.length + 1);
        for (uint256 i; i < proof.length; ++i) {
            if (i < truncated.length) truncated[i] = proof[i];
            extended[i] = proof[i];
        }
        extended[proof.length] = keccak256("extra sibling");

        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        drop.claim(2, leaves[2], tampered);
        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        drop.claim(2, leaves[2], truncated);
        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        drop.claim(2, leaves[2], extended);
        // A path that belongs to another leaf, and a hash that is in no tree.
        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        drop.claim(2, leaves[2], _proofOf(leaves, 5));
        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        drop.claim(2, _leaf(2, mallory), proof);
        _assertUnused(drop, 2);

        drop.claim(2, leaves[2], proof);
        _assertClaim(2, address(this), leaves[2], OPEN);
    }

    /// @dev The root is public, so offering it as its own leaf proves nothing about membership.
    function testRootWithEmptyProofIsRejected() public {
        uint64[2] memory times = [OPEN, CLOSE - 1];
        for (uint256 t; t < times.length; ++t) {
            vm.warp(times[t]);
            // verifyLeaf stays the plain OpenZeppelin check the brief specifies.
            assertTrue(shipped.verifyLeaf(ROOT, emptyProof));
            assertTrue(drop.verifyLeaf(treeRoot, emptyProof));
            for (uint256 index; index < 50; ++index) {
                vm.startPrank(mallory);
                vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
                shipped.claim(index, ROOT, emptyProof);
                vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
                drop.claim(index, treeRoot, emptyProof);
                vm.stopPrank();
                _assertUnused(shipped, index);
                _assertUnused(drop, index);
            }
        }
        // The index is still there for a claim with a real path.
        vm.prank(alice);
        drop.claim(0, leaves[0], _proofOf(leaves, 0));
        _assertClaim(0, alice, leaves[0], CLOSE - 1);
    }

    /// @dev The cost of refusing an empty path: a tree of one leaf, whose leaf is its root, has no claim.
    function testSingleLeafTreeHasNoAcceptedClaim() public {
        bytes32 only = _leaf(0, alice);
        TimeLockMerkleDropH10 single = _deployWithRoot(only);
        vm.warp(OPEN);
        assertTrue(single.verifyLeaf(only, emptyProof));
        vm.prank(alice);
        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        single.claim(0, only, emptyProof);
        _assertUnused(single, 0);
    }

    /// @dev Known limit, stated in the README: the vault checks the path the brief specifies and
    /// nothing else, so a valid (leaf, proof) is accepted from any caller at any unused index.
    function testRawLeafIsReusableAcrossIndicesAndCallersAtBitmapEdges() public {
        vm.warp(OPEN);
        bytes32[] memory proof = _proofOf(leaves, 0);
        uint256[5] memory indices = [uint256(0), 254, 255, 256, type(uint256).max];
        for (uint256 i; i < indices.length; ++i) {
            _assertUnused(drop, indices[i]);
            vm.prank(i % 2 == 0 ? alice : bob);
            drop.claim(indices[i], leaves[0], proof);
        }
        for (uint256 i; i < indices.length; ++i) {
            _assertClaim(indices[i], i % 2 == 0 ? alice : bob, leaves[0], OPEN);
        }
        _assertUnused(drop, 1);
        _assertUnused(drop, 257);
    }

    /// @dev Known limit, stated in the README: a raw bytes32 leaf has no domain separation, so a node
    /// on a published path verifies with the rest of that path. It still needs a sibling.
    function testInteriorNodeOfAPublishedPathVerifiesAsALeaf() public {
        vm.warp(OPEN);
        bytes32[] memory proof = _proofOf(leaves, 0);
        bytes32 node = _pair(leaves[0], proof[0]);
        bytes32[] memory rest = new bytes32[](proof.length - 1);
        for (uint256 i; i < rest.length; ++i) {
            rest[i] = proof[i + 1];
        }
        assertTrue(drop.verifyLeaf(node, rest));
        vm.prank(mallory);
        drop.claim(5, node, rest);
        _assertClaim(5, mallory, node, OPEN);
    }

    function testFuzzClaimWindow(uint256 index, uint64 elapsed, address caller, uint8 member) public {
        // Sample a day on either side as well as the entire open window.
        uint64 time = OPEN - 1 days + elapsed % (3 days);
        uint256 position = member % MEMBERS;
        bytes32[] memory proof = _proofOf(leaves, position);
        vm.warp(time);
        assertEq(drop.isWindowOpen(), time >= OPEN && time < CLOSE);
        vm.prank(caller);
        if (time < OPEN) {
            vm.expectRevert(TimeLockMerkleDropH10.NotYetUnlocked.selector);
        } else if (time >= CLOSE) {
            vm.expectRevert(TimeLockMerkleDropH10.DropExpired.selector);
        }
        drop.claim(index, leaves[position], proof);

        if (time >= OPEN && time < CLOSE) {
            _assertClaim(index, caller, leaves[position], time);
            _assertUnused(drop, index ^ 1);
            _assertUnused(drop, index ^ 256);
            vm.expectRevert(TimeLockMerkleDropH10.AlreadyClaimed.selector);
            drop.claim(index, leaves[position], proof);
        } else {
            _assertUnused(drop, index);
        }
    }

    /// @dev No leaf at all, the root included, is accepted without a sibling anywhere in the window.
    function testFuzzEmptyPathNeverClaims(uint256 index, bytes32 leaf, address caller, uint32 elapsed, bool useRoot)
        public
    {
        vm.warp(OPEN + elapsed % 1 days);
        vm.startPrank(caller);
        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        shipped.claim(index, useRoot ? ROOT : leaf, emptyProof);
        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        drop.claim(index, useRoot ? treeRoot : leaf, emptyProof);
        vm.stopPrank();
        _assertUnused(shipped, index);
        _assertUnused(drop, index);
    }

    function testFuzzTamperedPathIsRejected(uint256 index, uint8 member, uint8 level, bytes32 sibling) public {
        uint256 position = member % MEMBERS;
        bytes32[] memory proof = _proofOf(leaves, position);
        uint256 at = level % proof.length;
        vm.assume(sibling != proof[at]);
        proof[at] = sibling;
        vm.warp(OPEN);
        assertFalse(drop.verifyLeaf(leaves[position], proof));
        vm.expectRevert(TimeLockMerkleDropH10.InvalidProof.selector);
        drop.claim(index, leaves[position], proof);
        _assertUnused(drop, index);
    }

    function _assertUnused(TimeLockMerkleDropH10 vault, uint256 index) private view {
        assertFalse(vault.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = vault.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _assertClaim(uint256 index, address expectedCaller, bytes32 expectedLeaf, uint64 expectedTime)
        private
        view
    {
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, expectedCaller);
        assertEq(leaf, expectedLeaf);
        assertEq(claimedAt, expectedTime);
    }
}
