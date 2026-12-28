// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @dev Does work on receipt, so a sweep that forwards too little gas would be visible.
contract BookkeepingRecipient {
    uint256 public receipts;
    uint256 public total;

    event Received(address indexed from, uint256 amount);

    receive() external payable {
        ++receipts;
        total += msg.value;
        emit Received(msg.sender, msg.value);
    }
}

contract RejectingRecipient {
    error Refused();

    receive() external payable {
        revert Refused();
    }
}

/// @dev Never returns: consumes everything it is forwarded.
contract GasBurningRecipient {
    receive() external payable {
        while (true) {}
    }
}

/// @dev Sends half of what it receives straight back while the sweep is still running.
contract BouncingRecipient {
    receive() external payable {
        (bool ok,) = msg.sender.call{value: msg.value / 2}("");
        require(ok, "bounce refused");
    }
}
