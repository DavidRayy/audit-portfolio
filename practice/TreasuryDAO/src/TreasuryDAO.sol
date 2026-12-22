// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/**
 * TreasuryDAO
 * ------------
 * DAO governance + treasury contract.
 * Deployment context (untuk Template B / OPSEC review):
 *  - Multisig admin: 3-of-5 Gnosis Safe, 2 signer memakai hot wallet di server yang sama
 *    dengan bot backend (overlap infrastruktur — dicatat untuk audit off-chain).
 *  - Tidak ada hardware wallet untuk signer treasury.
 *  - Tidak ada timelock on-chain terpisah; tim mengandalkan "gentlemen's agreement"
 *    24 jam sebelum eksekusi proposal treasury (ilusi timelock off-chain).
 */

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

contract TreasuryDAO {
    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------

    address public admin;
    IERC20 public govToken;

    uint256 public proposalCount;
    uint256 public constant VOTING_PERIOD = 3 days;
    uint256 public constant QUORUM_BPS = 2000; // 20%

    struct Proposal {
        address proposer;
        address target;
        uint256 value;
        bytes data;
        string description;
        uint256 startTime;
        uint256 forVotes;
        uint256 againstVotes;
        bool executed;
        bool canceled;
    }

    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => bool)) public hasVoted;
    mapping(address => uint256) public lastProposalTime;

    event ProposalCreated(uint256 indexed id, address indexed proposer, address target, uint256 value);
    event Voted(uint256 indexed id, address indexed voter, bool support, uint256 weight);
    event ProposalExecuted(uint256 indexed id);
    event ProposalCanceled(uint256 indexed id);
    event TreasuryWithdrawn(address indexed token, address indexed to, uint256 amount);
    event AdminChanged(address indexed oldAdmin, address indexed newAdmin);

    modifier onlyAdmin() {
        require(msg.sender == admin, "not admin");
        _;
    }

    constructor(address _govToken, address _admin) {
        govToken = IERC20(_govToken);
        admin = _admin;
    }

    // ------------------------------------------------------------------
    // Proposal creation
    // ------------------------------------------------------------------

    function propose(
        address target,
        uint256 value,
        bytes calldata data,
        string calldata description
    ) external returns (uint256) {
        // Cooldown per-address, tapi tidak ada minimum token holding requirement.
        require(
            block.timestamp >= lastProposalTime[msg.sender] + 1 hours,
            "cooldown active"
        );

        proposalCount += 1;
        uint256 id = proposalCount;

        Proposal storage p = proposals[id];
        p.proposer = msg.sender;
        p.target = target;
        p.value = value;
        p.data = data;
        p.description = description;
        p.startTime = block.timestamp;

        lastProposalTime[msg.sender] = block.timestamp;

        emit ProposalCreated(id, msg.sender, target, value);
        return id;
    }

    function cancelProposal(uint256 id) external {
        Proposal storage p = proposals[id];
        require(msg.sender == p.proposer || msg.sender == admin, "not authorized");
        require(!p.executed, "already executed");
        p.canceled = true;
        emit ProposalCanceled(id);
    }

    // ------------------------------------------------------------------
    // Voting
    // ------------------------------------------------------------------

    function vote(uint256 id, bool support) external {
        Proposal storage p = proposals[id];
        require(p.startTime != 0, "proposal not found");
        require(!p.canceled, "canceled");
        require(
            block.timestamp <= p.startTime + VOTING_PERIOD,
"voting closed"
        );
        require(!hasVoted[id][msg.sender], "already voted");

        // Voting power dibaca langsung dari balance saat ini, tanpa snapshot block.
        uint256 weight = govToken.balanceOf(msg.sender);
        require(weight > 0, "no voting power");

        hasVoted[id][msg.sender] = true;

        if (support) {
            p.forVotes += weight;
        } else {
            p.againstVotes += weight;
        }

        emit Voted(id, msg.sender, support, weight);
    }

    function delegateVote(uint256 id, address delegatee, bool support) external {
        // Fungsi delegasi vote: caller mengizinkan delegatee memakai balance caller.
        // Tidak ada pengecekan apakah delegatee sudah vote sebelumnya dengan token lain,
        // dan tidak ada snapshot — sengaja disusun mirip pola lama tapi jalur berbeda.
        Proposal storage p = proposals[id];
        require(p.startTime != 0, "proposal not found");
        require(!p.canceled, "canceled");
        require(
            block.timestamp <= p.startTime + VOTING_PERIOD,
            "voting closed"
        );
        require(!hasVoted[id][delegatee], "delegatee already voted");

        uint256 weight = govToken.balanceOf(msg.sender);
        require(weight > 0, "no voting power");

        hasVoted[id][delegatee] = true;

        if (support) {
            p.forVotes += weight;
        } else {
            p.againstVotes += weight;
        }

        emit Voted(id, delegatee, support, weight);
    }

    // ------------------------------------------------------------------
    // Execution
    // ------------------------------------------------------------------

    function execute(uint256 id) external {
        Proposal storage p = proposals[id];
        require(p.startTime != 0, "proposal not found");
        require(!p.canceled, "canceled");
        require(!p.executed, "already executed");
        require(
            block.timestamp > p.startTime + VOTING_PERIOD,
            "voting still active"
        );

        uint256 totalSupply = _totalSupplyApprox();
        uint256 quorum = (totalSupply * QUORUM_BPS) / 10000;
        require(p.forVotes + p.againstVotes >= quorum, "quorum not met");
        require(p.forVotes > p.againstVotes, "proposal rejected");

        p.executed = true;

        // Arbitrary call ke target manapun dengan data manapun, tanpa whitelist.
        (bool success, ) = p.target.call{value: p.value}(p.data);
        require(success, "execution failed");

        emit ProposalExecuted(id);
    }

    function _totalSupplyApprox() internal view returns (uint256) {
        // Placeholder kasar: dalam implementasi nyata harusnya baca totalSupply()
        // dari govToken, tapi di sini sengaja disederhanakan sebagai balance
        // kontrak DAO sendiri ditambah konstanta — cek relevansi terhadap quorum bypass.
        return govToken.balanceOf(address(this)) + 1_000_000 ether;
    }

    // ------------------------------------------------------------------
    // Treasury management
    // ------------------------------------------------------------------

    function depositToken(address token, uint256 amount) external {
        IERC20(token).transferFrom(msg.sender, address(this), amount);
    }

    function withdrawTreasury(address token, address to, uint256 amount) external onlyAdmin {
        // Return value dari transfer() tidak dicek.
        IERC20(token).transfer(to, amount);
        emit TreasuryWithdrawn(token, to, amount);
    }

    function withdrawETH(address payable to, uint256 amount) external onlyAdmin {
        require(address(this).balance >= amount, "insufficient balance");
        (bool sent, ) = to.call{value: amount}("");
        require(sent, "ETH transfer failed");
    }

    // ------------------------------------------------------------------
    // Admin management
    // ------------------------------------------------------------------

    function changeAdmin(address newAdmin) external onlyAdmin {
        require(newAdmin != address(0), "zero address");
        address old
= admin;
        admin = newAdmin;
        emit AdminChanged(old, newAdmin);
    }

    // Fungsi emergency yang bisa langsung menarik seluruh treasury tanpa proposal,
    // dipanggil oleh admin tunggal (multisig), tanpa delay/timelock apapun.
    function emergencyWithdrawAll(address token, address to) external onlyAdmin {
        uint256 bal = IERC20(token).balanceOf(address(this));
        IERC20(token).transfer(to, bal);
        emit TreasuryWithdrawn(token, to, bal);
    }

    // ------------------------------------------------------------------
    // View helpers
    // ------------------------------------------------------------------

    function getProposal(uint256 id)
        external
        view
        returns (
            address proposer,
            address target,
            uint256 value,
            uint256 startTime,
            uint256 forVotes,
            uint256 againstVotes,
            bool executed,
            bool canceled
        )
    {
        Proposal storage p = proposals[id];
        return (
            p.proposer,
            p.target,
            p.value,
            p.startTime,
            p.forVotes,
            p.againstVotes,
            p.executed,
            p.canceled
        );
    }

    function isVotingActive(uint256 id) external view returns (bool) {
        Proposal storage p = proposals[id];
        return p.startTime != 0 &&
            !p.canceled &&
            block.timestamp <= p.startTime + VOTING_PERIOD;
    }

    receive() external payable {}
}
