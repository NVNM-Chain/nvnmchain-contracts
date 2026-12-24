// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

/// `layout/anchoring.init.bin`, the build Tempo places at T12. It keeps records in storage, which
/// is what an upgrade to this source finds.
abstract contract PinnedBuild is Test {
    function _pinned() internal returns (address impl) {
        bytes memory init = vm.parseBytes(vm.trim(vm.readFile("layout/anchoring.init.bin")));
        assembly ("memory-safe") {
            impl := create(0, add(init, 0x20), mload(init))
        }
        assertTrue(impl != address(0), "the pinned build deploys");
    }
}
