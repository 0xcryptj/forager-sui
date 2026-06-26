module forager_sui::rebate_router;

use std::ascii::String;
use std::type_name;
use sui::coin::{Self, Coin};
use sui::event;
use sui::sui::SUI;

const VERSION: u64 = 1;

const MAX_FEE_BPS: u16 = 1000;
const BPS_DIVISOR: u128 = 10_000;

const BURN_SINK: address = @0xdead;

const EBpsTooHigh: u64 = 1;
const EWrongVersion: u64 = 2;
const EFeeExceedsConfig: u64 = 3;
const ERebateZero: u64 = 4;

public struct Config has key {
    id: UID,
    version: u64,
    fee_recipient: address,
    fee_bps: u16,
}

public struct AdminCap has key, store {
    id: UID,
}

public struct ConfigInitialized has copy, drop {
    config_id: ID,
    fee_recipient: address,
    fee_bps: u16,
}

public struct FeeRecipientUpdated has copy, drop {
    config_id: ID,
    old_recipient: address,
    new_recipient: address,
}

public struct FeeBpsUpdated has copy, drop {
    config_id: ID,
    old_bps: u16,
    new_bps: u16,
}

public struct CoinClosed has copy, drop {
    coin_type: String,
    owner: address,
}

public struct CoinBurned has copy, drop {
    coin_type: String,
    amount: u64,
    owner: address,
}

public struct FeeCollected has copy, drop {
    config_id: ID,
    payer: address,
    recipient: address,
    amount: u64,
    declared_gross_rebate: u64,
}

fun init(ctx: &mut TxContext) {
    let sender = ctx.sender();
    let config = Config {
        id: object::new(ctx),
        version: VERSION,
        fee_recipient: sender,
        fee_bps: 500,
    };
    event::emit(ConfigInitialized {
        config_id: object::id(&config),
        fee_recipient: sender,
        fee_bps: 500,
    });
    transfer::share_object(config);
    transfer::transfer(AdminCap { id: object::new(ctx) }, sender);
}

public fun close_zero_coin<T>(coin: Coin<T>, ctx: &TxContext) {
    let coin_type = type_name::into_string(type_name::with_defining_ids<T>());
    coin::destroy_zero(coin);
    event::emit(CoinClosed { coin_type, owner: ctx.sender() });
}

public fun burn_coin_full<T>(coin: Coin<T>, ctx: &TxContext) {
    let coin_type = type_name::into_string(type_name::with_defining_ids<T>());
    let amount = coin::value(&coin);
    transfer::public_transfer(coin, BURN_SINK);
    event::emit(CoinBurned { coin_type, amount, owner: ctx.sender() });
}

public fun burn_coin_portion<T>(
    coin: &mut Coin<T>,
    amount: u64,
    ctx: &mut TxContext,
) {
    let portion = coin::split(coin, amount, ctx);
    let coin_type = type_name::into_string(type_name::with_defining_ids<T>());
    transfer::public_transfer(portion, BURN_SINK);
    event::emit(CoinBurned { coin_type, amount, owner: ctx.sender() });
}

public fun collect_fee(
    config: &Config,
    fee: Coin<SUI>,
    declared_gross_rebate: u64,
    ctx: &TxContext,
) {
    assert!(config.version == VERSION, EWrongVersion);
    assert!(declared_gross_rebate > 0, ERebateZero);
    let amount = coin::value(&fee);
    let lhs = (amount as u128) * BPS_DIVISOR;
    let rhs = (declared_gross_rebate as u128) * (config.fee_bps as u128);
    assert!(lhs <= rhs, EFeeExceedsConfig);
    let recipient = config.fee_recipient;
    transfer::public_transfer(fee, recipient);
    event::emit(FeeCollected {
        config_id: object::id(config),
        payer: ctx.sender(),
        recipient,
        amount,
        declared_gross_rebate,
    });
}

public fun set_fee_recipient(
    _admin: &AdminCap,
    config: &mut Config,
    new_recipient: address,
) {
    let old = config.fee_recipient;
    config.fee_recipient = new_recipient;
    event::emit(FeeRecipientUpdated {
        config_id: object::id(config),
        old_recipient: old,
        new_recipient,
    });
}

public fun set_fee_bps(
    _admin: &AdminCap,
    config: &mut Config,
    new_bps: u16,
) {
    assert!(new_bps <= MAX_FEE_BPS, EBpsTooHigh);
    let old = config.fee_bps;
    config.fee_bps = new_bps;
    event::emit(FeeBpsUpdated {
        config_id: object::id(config),
        old_bps: old,
        new_bps,
    });
}

public fun fee_recipient(config: &Config): address { config.fee_recipient }
public fun fee_bps(config: &Config): u16 { config.fee_bps }
public fun version(config: &Config): u64 { config.version }

#[test_only]
public fun init_for_testing(ctx: &mut TxContext) {
    init(ctx);
}
