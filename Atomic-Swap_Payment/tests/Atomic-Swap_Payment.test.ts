import { describe, it, expect, beforeEach } from 'vitest';
import { Clarinet, Tx, Chain, Account, types } from '@hirosystems/clarinet-js';

describe('Atomic Swap Contract', () => {
  let chain: Chain;
  let accounts: Map<string, Account>;
  let deployer: Account;
  let alice: Account;
  let bob: Account;

  beforeEach(() => {
    const clarinet = new Clarinet();
    chain = clarinet.createEmptyChain();
    accounts = clarinet.getAccounts();
    deployer = accounts.get('deployer')!;
    alice = accounts.get('wallet_1')!;
    bob = accounts.get('wallet_2')!;
  });

  it('should initiate a swap successfully', () => {
    const swapId = '0x' + '1'.repeat(64);
    const secretHash = '0x' + 'a'.repeat(64);
    const timelockDuration = 200;
    const amount = 1000000; // 1 STX

    let block = chain.mineBlock([
      Tx.contractCall('atomic-swap', 'initiate-swap', [
        types.buff(swapId),
        types.principal(bob.address),
        types.buff(secretHash),
        types.uint(timelockDuration),
        types.uint(amount)
      ], alice.address)
    ]);

    expect(block.receipts).toHaveLength(1);
    expect(block.receipts[0].result).toMatch(/^\(ok /);
  });

  it('should get swap details correctly', () => {
    const swapId = '0x' + '2'.repeat(64);
    const secretHash = '0x' + 'b'.repeat(64);
    const timelockDuration = 200;
    const amount = 2000000; // 2 STX

    // First initiate the swap
    let block = chain.mineBlock([
      Tx.contractCall('atomic-swap', 'initiate-swap', [
        types.buff(swapId),
        types.principal(bob.address),
        types.buff(secretHash),
        types.uint(timelockDuration),
        types.uint(amount)
      ], alice.address)
    ]);

    expect(block.receipts[0].result).toMatch(/^\(ok /);

    // Then get swap details
    let swapDetails = chain.callReadOnlyFn(
      'atomic-swap',
      'get-swap',
      [types.buff(swapId)],
      alice.address
    );

    expect(swapDetails.result).toMatch(/^\(some /);
  });

  it('should redeem swap with correct secret', () => {
    const swapId = '0x' + '3'.repeat(64);
    const secret = '0x' + 'c'.repeat(64);
    const secretHash = '0xe3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'; // sha256 of secret
    const timelockDuration = 200;
    const amount = 1500000; // 1.5 STX

    // Initiate swap
    let block1 = chain.mineBlock([
      Tx.contractCall('atomic-swap', 'initiate-swap', [
        types.buff(swapId),
        types.principal(bob.address),
        types.buff(secretHash),
        types.uint(timelockDuration),
        types.uint(amount)
      ], alice.address)
    ]);

    expect(block1.receipts[0].result).toMatch(/^\(ok /);

    // Redeem swap
    let block2 = chain.mineBlock([
      Tx.contractCall('atomic-swap', 'redeem-swap', [
        types.buff(swapId),
        types.buff(secret)
      ], bob.address)
    ]);

    expect(block2.receipts[0].result).toMatch(/^\(ok /);
  });

  it('should refund swap after timelock expiry', () => {
    const swapId = '0x' + '4'.repeat(64);
    const secretHash = '0x' + 'd'.repeat(64);
    const timelockDuration = 1; // Very short timelock
    const amount = 500000; // 0.5 STX

    // Initiate swap
    let block1 = chain.mineBlock([
      Tx.contractCall('atomic-swap', 'initiate-swap', [
        types.buff(swapId),
        types.principal(bob.address),
        types.buff(secretHash),
        types.uint(timelockDuration),
        types.uint(amount)
      ], alice.address)
    ]);

    expect(block1.receipts[0].result).toMatch(/^\(ok /);

    // Mine blocks to expire timelock
    chain.mineEmptyBlockUntil(chain.blockHeight + 10);

    // Refund swap
    let block2 = chain.mineBlock([
      Tx.contractCall('atomic-swap', 'refund-swap', [
        types.buff(swapId)
      ], alice.address)
    ]);

    expect(block2.receipts[0].result).toMatch(/^\(ok /);
  });

  it('should prevent unauthorized redeem', () => {
    const swapId = '0x' + '5'.repeat(64);
    const secret = '0x' + 'e'.repeat(64);
    const secretHash = '0x' + 'f'.repeat(64);
    const timelockDuration = 200;
    const amount = 1000000; // 1 STX

    // Initiate swap
    let block1 = chain.mineBlock([
      Tx.contractCall('atomic-swap', 'initiate-swap', [
        types.buff(swapId),
        types.principal(bob.address),
        types.buff(secretHash),
        types.uint(timelockDuration),
        types.uint(amount)
      ], alice.address)
    ]);

    expect(block1.receipts[0].result).toMatch(/^\(ok /);

    // Try to redeem with wrong participant (alice instead of bob)
    let block2 = chain.mineBlock([
      Tx.contractCall('atomic-swap', 'redeem-swap', [
        types.buff(swapId),
        types.buff(secret)
      ], alice.address)
    ]);

    expect(block2.receipts[0].result).toMatch(/^\(err u100\)/); // ERR_UNAUTHORIZED
  });

  it('should prevent double spending', () => {
    const swapId = '0x' + '6'.repeat(64);
    const timelockDuration = 200;
    const amount = 1000000; // 1 STX

    // Try to initiate same swap twice
    let block = chain.mineBlock([
      Tx.contractCall('atomic-swap', 'initiate-swap', [
        types.buff(swapId),
        types.principal(bob.address),
        types.buff('0x' + 'a'.repeat(64)),
        types.uint(timelockDuration),
        types.uint(amount)
      ], alice.address),
      Tx.contractCall('atomic-swap', 'initiate-swap', [
        types.buff(swapId), // Same swap ID
        types.principal(bob.address),
        types.buff('0x' + 'b'.repeat(64)),
        types.uint(timelockDuration),
        types.uint(amount)
      ], alice.address)
    ]);

    expect(block.receipts).toHaveLength(2);
    expect(block.receipts[0].result).toMatch(/^\(ok /);
    expect(block.receipts[1].result).toMatch(/^\(err u102\)/); // ERR_SWAP_ALREADY_EXISTS
  });

  it('should check swap activity status', () => {
    const swapId = '0x' + '7'.repeat(64);
    const secretHash = '0x' + 'g'.repeat(64);
    const timelockDuration = 200;
    const amount = 1000000; // 1 STX

    // Check inactive swap (doesn't exist)
    let activeCheck1 = chain.callReadOnlyFn(
      'atomic-swap',
      'is-swap-active',
      [types.buff(swapId)],
      alice.address
    );
    expect(activeCheck1.result).toBe('false');

    // Initiate swap
    let block = chain.mineBlock([
      Tx.contractCall('atomic-swap', 'initiate-swap', [
        types.buff(swapId),
        types.principal(bob.address),
        types.buff(secretHash),
        types.uint(timelockDuration),
        types.uint(amount)
      ], alice.address)
    ]);

    expect(block.receipts[0].result).toMatch(/^\(ok /);

    // Check active swap
    let activeCheck2 = chain.callReadOnlyFn(
      'atomic-swap',
      'is-swap-active',
      [types.buff(swapId)],
      alice.address
    );
    expect(activeCheck2.result).toBe('true');
  });
});