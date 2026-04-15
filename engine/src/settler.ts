/**
 * Settler — batches MatchResults and submits them to PerpEngine.sol.
 *
 * The settler runs on a timer and a size threshold:
 *   - Flush every BATCH_INTERVAL_MS (e.g., 2 seconds), or
 *   - Flush when pending batch reaches MAX_BATCH_SIZE (50)
 *
 * Each MatchResult is ECDSA-signed with the engine's private key before
 * submission. The on-chain PerpEngine.batchSettle() verifies all signatures
 * atomically — if any signature is invalid the entire batch reverts.
 *
 * Gas cost model: ~120k gas per settlement + ~30k per additional fill in
 * the same batch. At 50 fills/batch that's ~1.6M gas, well within the 30M
 * block limit. We target 20-fill batches to leave headroom.
 */

import { ethers, Wallet, JsonRpcProvider, Contract } from "ethers";
import { MatchResult } from "./types";

const MAX_BATCH_SIZE = 20;
const BATCH_INTERVAL_MS = 2000;

// Minimal ABI — only the functions the settler calls
const PERP_ENGINE_ABI = [
  "function batchSettle((bytes32,address,address,uint8,uint256,uint256,uint256,uint256,uint256,uint256)[] calldata results, bytes[] calldata sigs) external",
  "function settleTrade((bytes32,address,address,uint8,uint256,uint256,uint256,uint256,uint256,uint256) calldata result, bytes calldata sig) external",
];

export class Settler {
  private pending: MatchResult[] = [];
  private timer: ReturnType<typeof setTimeout> | null = null;
  private readonly contract: Contract;
  private readonly signer: Wallet;
  private flushCount = 0;
  private totalSettled = 0;

  constructor(
    private readonly enginePrivateKey: string,
    private readonly contractAddress: string,
    private readonly provider: JsonRpcProvider
  ) {
    this.signer = new Wallet(enginePrivateKey, provider);
    this.contract = new Contract(contractAddress, PERP_ENGINE_ABI, this.signer);
  }

  /**
   * Queue a MatchResult for on-chain settlement.
   * Triggers an immediate flush if the batch reaches MAX_BATCH_SIZE.
   */
  queue(result: MatchResult): void {
    this.pending.push(result);

    if (this.pending.length >= MAX_BATCH_SIZE) {
      this.flush();
      return;
    }

    // Start the timer only when the first item is queued
    if (this.timer === null) {
      this.timer = setTimeout(() => this.flush(), BATCH_INTERVAL_MS);
    }
  }

  /**
   * Flush all pending results to the chain.
   * Called by the timer and by queue() when batch is full.
   */
  async flush(): Promise<void> {
    if (this.timer !== null) {
      clearTimeout(this.timer);
      this.timer = null;
    }

    if (this.pending.length === 0) return;

    const batch = this.pending.splice(0, MAX_BATCH_SIZE);
    this.flushCount++;

    try {
      const sigs = await Promise.all(batch.map((r) => this.signResult(r)));
      const encoded = batch.map(encodeMatchResult);

      let tx: ethers.TransactionResponse;
      if (batch.length === 1) {
        tx = await this.contract.settleTrade(encoded[0], sigs[0]);
      } else {
        tx = await this.contract.batchSettle(encoded, sigs);
      }

      const receipt = await tx.wait();
      this.totalSettled += batch.length;

      console.log(
        `[Settler] Flush #${this.flushCount}: ${batch.length} results settled. ` +
          `gasUsed=${receipt?.gasUsed} totalSettled=${this.totalSettled}`
      );
    } catch (err) {
      console.error(`[Settler] Flush #${this.flushCount} failed:`, err);
      // Re-queue failed batch — in production add retry limits and dead-letter queue
      this.pending.unshift(...batch);
    }
  }

  /**
   * ECDSA-sign a MatchResult struct.
   *
   * The on-chain contract verifies: ecrecover(ethSignedMessageHash(keccak256(abi.encode(result))), sig)
   * must equal the authorized engine address.
   */
  private async signResult(result: MatchResult): Promise<string> {
    const encoded = ethers.AbiCoder.defaultAbiCoder().encode(
      [
        "bytes32",  // marketId
        "address",  // maker
        "address",  // taker
        "uint8",    // makerSide
        "uint256",  // price
        "uint256",  // quantity
        "uint256",  // makerFee
        "uint256",  // takerFee
        "uint256",  // timestamp
        "uint256",  // nonce
      ],
      [
        result.marketId,
        result.maker,
        result.taker,
        result.makerSide === "LONG" ? 0 : 1,
        result.price,
        result.quantity,
        result.makerFee,
        result.takerFee,
        result.timestamp,
        result.nonce,
      ]
    );

    const hash = ethers.keccak256(encoded);
    // ethers.signMessage prepends "\x19Ethereum Signed Message:\n32" — matches on-chain toEthSignedMessageHash
    return this.signer.signMessage(ethers.getBytes(hash));
  }

  getStats() {
    return {
      pending: this.pending.length,
      flushCount: this.flushCount,
      totalSettled: this.totalSettled,
    };
  }
}

/** Encode MatchResult to the ABI tuple format expected by PerpEngine */
function encodeMatchResult(r: MatchResult): [string, string, string, number, bigint, bigint, bigint, bigint, number, bigint] {
  return [
    r.marketId,
    r.maker,
    r.taker,
    r.makerSide === "LONG" ? 0 : 1,
    r.price,
    r.quantity,
    r.makerFee,
    r.takerFee,
    r.timestamp,
    r.nonce,
  ];
}
