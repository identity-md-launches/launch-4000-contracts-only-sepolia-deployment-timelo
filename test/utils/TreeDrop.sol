// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH10} from "../../src/TimeLockMerkleDropH10.sol";

/// @notice Test scaffolding for claims that carry a real sibling path.
/// @dev The campaign's tree behind MERKLE_ROOT is not part of this repository, so no test can hold a
/// nonempty proof for the shipped root. `_deployWithRoot` deploys the real contract and swaps only
/// the 32 bytes of the root constant in its runtime code, leaving every instruction of claim() as built.
abstract contract TreeDrop is Test {
    /// @dev Deploys the vault, then replaces each occurrence of the compiled root with `root`.
    function _deployWithRoot(bytes32 root) internal returns (TimeLockMerkleDropH10 drop) {
        drop = new TimeLockMerkleDropH10();
        bytes32 original = drop.MERKLE_ROOT();
        bytes memory code = address(drop).code;
        uint256 replaced;
        for (uint256 i; i + 32 <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word == original) {
                assembly ("memory-safe") {
                    mstore(add(add(code, 32), i), root)
                }
                ++replaced;
                i += 31;
            }
        }
        assertGt(replaced, 0, "root constant not found in runtime code");
        vm.etch(address(drop), code);
        assertEq(drop.MERKLE_ROOT(), root, "root was not swapped");
    }

    /// @dev An example leaf format (OpenZeppelin StandardMerkleTree style). The vault does not check it.
    function _leaf(uint256 index, address account) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(index, account))));
    }

    /// @dev Sorted-pair Keccak, as OpenZeppelin's MerkleProof hashes a node with its sibling.
    function _pair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    /// @dev Root of a complete tree. `leaves.length` must be a power of two.
    function _rootOf(bytes32[] memory leaves) internal pure returns (bytes32) {
        (bytes32 root,) = _walk(leaves, 0);
        return root;
    }

    /// @dev Sibling path of `leaves[position]`, from the leaf toward the root.
    function _proofOf(bytes32[] memory leaves, uint256 position) internal pure returns (bytes32[] memory proof) {
        (, proof) = _walk(leaves, position);
    }

    function _walk(bytes32[] memory leaves, uint256 position)
        private
        pure
        returns (bytes32 root, bytes32[] memory proof)
    {
        uint256 width = leaves.length;
        require(width != 0 && width & (width - 1) == 0, "leaf count must be a power of two");
        bytes32[] memory nodes = new bytes32[](width);
        for (uint256 i; i < width; ++i) {
            nodes[i] = leaves[i];
        }
        uint256 depth;
        for (uint256 w = width; w > 1; w /= 2) {
            ++depth;
        }
        proof = new bytes32[](depth);
        for (uint256 level; level < depth; ++level) {
            proof[level] = nodes[position ^ 1];
            width /= 2;
            for (uint256 i; i < width; ++i) {
                nodes[i] = _pair(nodes[2 * i], nodes[2 * i + 1]);
            }
            position /= 2;
        }
        root = nodes[0];
    }
}
