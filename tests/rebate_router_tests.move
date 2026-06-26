#[test_only]
module forager_sui::rebate_router_tests;

use forager_sui::rebate_router::{Self, Config, AdminCap, EFeeExceedsConfig, EBpsTooHigh, ERebateZero};
use sui::coin;
use sui::sui::SUI;
use sui::test_scenario as ts;
use std::unit_test;

const ADMIN: address = @0xA1;
const USER: address = @0xB0B;
const NEW_RECIPIENT: address = @0xFEE;

public struct FAKE has drop {}

#[test]
fun init_creates_config_and_admin_cap() {
    let mut sc = ts::begin(ADMIN);
    rebate_router::init_for_testing(sc.ctx());

    sc.next_tx(ADMIN);
    let config = sc.take_shared<Config>();
    assert!(rebate_router::version(&config) == 1, 0);
    assert!(rebate_router::fee_bps(&config) == 500, 1);
    assert!(rebate_router::fee_recipient(&config) == ADMIN, 2);
    ts::return_shared(config);

    let cap = sc.take_from_sender<AdminCap>();
    sc.return_to_sender(cap);

    sc.end();
}

#[test]
fun close_zero_coin_destroys_input() {
    let mut sc = ts::begin(USER);
    let zero = coin::zero<FAKE>(sc.ctx());
    rebate_router::close_zero_coin(zero, sc.ctx());
    sc.end();
}

#[test]
fun burn_coin_full_transfers_to_sink() {
    let mut sc = ts::begin(USER);
    let c = coin::mint_for_testing<FAKE>(1_000, sc.ctx());
    rebate_router::burn_coin_full(c, sc.ctx());
    sc.end();
}

#[test]
fun burn_coin_portion_splits_and_transfers() {
    let mut sc = ts::begin(USER);
    let mut c = coin::mint_for_testing<FAKE>(1_000, sc.ctx());
    rebate_router::burn_coin_portion(&mut c, 250, sc.ctx());
    assert!(coin::value(&c) == 750, 0);
    unit_test::destroy(c);
    sc.end();
}

#[test]
fun collect_fee_within_cap_succeeds() {
    let mut sc = ts::begin(ADMIN);
    rebate_router::init_for_testing(sc.ctx());

    sc.next_tx(USER);
    let config = sc.take_shared<Config>();
    // 5% of 10_000 = 500 — exactly at the configured cap
    let fee = coin::mint_for_testing<SUI>(500, sc.ctx());
    rebate_router::collect_fee(&config, fee, 10_000, sc.ctx());
    ts::return_shared(config);
    sc.end();
}

#[test, expected_failure(abort_code = EFeeExceedsConfig)]
fun collect_fee_over_cap_aborts() {
    let mut sc = ts::begin(ADMIN);
    rebate_router::init_for_testing(sc.ctx());

    sc.next_tx(USER);
    let config = sc.take_shared<Config>();
    // 501 > 5% of 10_000
    let fee = coin::mint_for_testing<SUI>(501, sc.ctx());
    rebate_router::collect_fee(&config, fee, 10_000, sc.ctx());
    ts::return_shared(config);
    sc.end();
}

#[test, expected_failure(abort_code = ERebateZero)]
fun collect_fee_zero_rebate_aborts() {
    let mut sc = ts::begin(ADMIN);
    rebate_router::init_for_testing(sc.ctx());

    sc.next_tx(USER);
    let config = sc.take_shared<Config>();
    let fee = coin::mint_for_testing<SUI>(0, sc.ctx());
    rebate_router::collect_fee(&config, fee, 0, sc.ctx());
    ts::return_shared(config);
    sc.end();
}

#[test]
fun admin_can_rotate_fee_recipient() {
    let mut sc = ts::begin(ADMIN);
    rebate_router::init_for_testing(sc.ctx());

    sc.next_tx(ADMIN);
    let cap = sc.take_from_sender<AdminCap>();
    let mut config = sc.take_shared<Config>();
    rebate_router::set_fee_recipient(&cap, &mut config, NEW_RECIPIENT);
    assert!(rebate_router::fee_recipient(&config) == NEW_RECIPIENT, 0);
    ts::return_shared(config);
    sc.return_to_sender(cap);
    sc.end();
}

#[test]
fun admin_can_lower_fee_bps() {
    let mut sc = ts::begin(ADMIN);
    rebate_router::init_for_testing(sc.ctx());

    sc.next_tx(ADMIN);
    let cap = sc.take_from_sender<AdminCap>();
    let mut config = sc.take_shared<Config>();
    rebate_router::set_fee_bps(&cap, &mut config, 300);
    assert!(rebate_router::fee_bps(&config) == 300, 0);
    ts::return_shared(config);
    sc.return_to_sender(cap);
    sc.end();
}

#[test, expected_failure(abort_code = EBpsTooHigh)]
fun set_fee_bps_over_max_aborts() {
    let mut sc = ts::begin(ADMIN);
    rebate_router::init_for_testing(sc.ctx());

    sc.next_tx(ADMIN);
    let cap = sc.take_from_sender<AdminCap>();
    let mut config = sc.take_shared<Config>();
    rebate_router::set_fee_bps(&cap, &mut config, 1001);
    ts::return_shared(config);
    sc.return_to_sender(cap);
    sc.end();
}
