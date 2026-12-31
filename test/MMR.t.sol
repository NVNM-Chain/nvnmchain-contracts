// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {MMR} from "../src/MMR.sol";
import {Proofs} from "./support/Proofs.sol";

contract MMRTest is Test {
    using MMR for MMR.Tree;

    MMR.Tree internal tree;
    bytes32[] internal commitments;

    /// The roots over `bytes32(1)`, `bytes32(2)`, … after each, computed in Python for the tempo
    /// precompile with the same hashing.
    function test_the_root_after_each_append_is_the_reference_one() public {
        bytes32[16] memory roots = [
            bytes32(0x5786039c2502cb1b5ff9a9f0b0b6957bb8b3f6489d20080f677236b2dd590dcd),
            0x9950fe45570c3e4c9c0241de506d53ba63bb5b4ceb7b3c0032148e32f1ab3d9d,
            0x036e11a04c28d071bc9b3961be683ff7eac4aad9234b6a21904de44b952cb3c9,
            0x9a444d98cfab773b89efcfe3749342cd1b072e8f2276f9f822fb1e19edabb77b,
            0xbbd0ad9fcc22a20f7adc962f214aba7710aed4d06063e7d722d65d07920a269d,
            0x950d9243a18618ebce2f7906ead2e5c9cfe719359d7b8635cf52ee4995c53631,
            0x237757481f6015968d2dd6b7784aa544f822d29f6a520bfae222c79c16051c14,
            0x2a43055cc8a7bb9202beebc4603c13e920c9c7f7e3bf26ca5178aad751d5b29e,
            0x8948ab91036932c2798daf8808b183438f08a6acb56cae4fe3d0db2ff999fd11,
            0x0dcc0e544f9c3d0d78a0b030257eb964bc1756e786ede2c565c24817885bee6c,
            0xbbe8d27929385c3988405fe38bf7a82136581ef7ea7a2f71634d9785eddaf1d7,
            0xd3ebf5629b714dde40059d9dd0bb940d3748ead5953aa63d5d7cc867354b28fa,
            0xbc438a6c52d1d3f2abea81fdd299bdfb9c8961b03e2adbeeff075db74971b2ae,
            0xd41583f4d63289dafc25e7b5beaefe0f1e453fe2b9f0ba50cdfa96e27689c9fe,
            0x7d75dea0b9798ddaa25f8a0d0e6222784f6ad299617a9128e7d75af3bf5eb81e,
            0xc60e652673b4bff570b066c5513bf939b9a69b21c5ad6802f3579166b660c2c2
        ];
        (uint64 none, bytes32[] memory peaks, bytes32 root) = tree.state();
        assertEq(none, 0);
        assertEq(peaks.length, 0);
        assertEq(root, 0);

        for (uint256 i = 0; i < roots.length; i++) {
            tree.append(bytes32(i + 1));
            uint64 leafCount;
            (leafCount,, root) = tree.state();
            assertEq(leafCount, i + 1);
            assertEq(root, roots[i]);
        }
    }

    /// Every leaf proves at every size, and another commitment in its place does not.
    function test_every_leaf_proves_against_the_peaks() public {
        for (uint256 size = 1; size <= 23; size++) {
            commitments.push(keccak256(abi.encode(size)));
            tree.append(commitments[size - 1]);
            (uint64 leafCount, bytes32[] memory peaks, bytes32 root) = tree.state();
            assertEq(root, Proofs.root(commitments));
            for (uint256 leaf = 0; leaf < size; leaf++) {
                bytes32[] memory siblings = Proofs.prove(commitments, leaf);
                assertTrue(Proofs.verify(commitments[leaf], leaf, siblings, leafCount, peaks));
                assertFalse(Proofs.verify(keccak256("another"), leaf, siblings, leafCount, peaks));
            }
        }
    }
}
