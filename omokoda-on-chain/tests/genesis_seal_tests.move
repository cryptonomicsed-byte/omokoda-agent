/// GenesisSeal / CitizenGenesis tests.
///
/// Run on a host with the Sui toolchain:
///   cd omokoda-on-chain && sui move test
///
/// NOTE: these were written on a host without a `sui` binary, so they have
/// NOT been executed. Treat a green run as the acceptance gate, not this file.
#[test_only]
module omokoda::genesis_seal_tests {
    use sui::test_scenario as ts;
    use sui::clock;
    use omokoda::citizen_genesis::{Self, CitizenGenesis};
    use omokoda::genesis_seal::{Self, GenesisSealCap, SealRegistry, Seal};

    const CROWN: address = @0xC0FFEE;
    const COUNCIL: address = @0xCAFE;

    // 2024-01-06T00:00:00Z = Saturday; 2024-01-07 = Sunday.
    const SATURDAY_MS: u64 = 1704499200000;
    const SUNDAY_MS: u64 = 1704585600000;

    // ===== happy path =====

    #[test]
    fun mints_one_seal_on_a_weekday() {
        let admin = CROWN;
        let scenario = ts::begin(admin);

        citizen_genesis::test_init(ts::ctx(&mut scenario));
        genesis_seal::test_init(ts::ctx(&mut scenario));

        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let cap = ts::take_from_sender<GenesisSealCap>(&scenario);
        genesis_seal::create_registry(cap, &genesis, CROWN, COUNCIL, ts::ctx(&mut scenario));
        ts::return_shared(genesis);

        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let mut reg = ts::take_shared<SealRegistry>(&scenario);
        let mut clock = clock::create_for_testing(ts::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, SUNDAY_MS);
        genesis_seal::mint(&mut reg, &genesis, @0xA, 1, 10, &clock, ts::ctx(&mut scenario));
        assert!(genesis_seal::total_supply(&reg) == 1, 100);
        assert!(*genesis_seal::root(&reg) == *citizen_genesis::root(&genesis), 101);
        // Independent Python hashlib.sha3_256 vector for the nine id-byte || slug entries.
        assert!(*citizen_genesis::root(&genesis) == x"9b51e153c090ac76eb933adaa5dc8c160cb340b22424b88143251d6b77c635c8", 105);
        ts::return_shared(reg);
        ts::return_shared(genesis);
        clock::destroy_for_testing(clock);

        ts::next_tx(&mut scenario, @0xA);
        let seal = ts::take_from_address<Seal>(&scenario, @0xA);
        assert!(genesis_seal::citizen_id(&seal) == 1, 102);
        assert!(*genesis_seal::slug(&seal) == b"esu", 103);
        assert!(genesis_seal::day(&seal) == 0, 104);
        ts::return_to_address(@0xA, seal);

        ts::end(scenario);
    }

    // ===== the bug from the .oso draft: sabbath must be reachable =====

    #[test]
    #[expected_failure(abort_code = 2, location = omokoda::genesis_seal)]
    fun sabbath_blocks_a_write_without_an_override() {
        let admin = CROWN;
        let scenario = ts::begin(admin);

        citizen_genesis::test_init(ts::ctx(&mut scenario));
        genesis_seal::test_init(ts::ctx(&mut scenario));

        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let cap = ts::take_from_sender<GenesisSealCap>(&scenario);
        genesis_seal::create_registry(cap, &genesis, CROWN, COUNCIL, ts::ctx(&mut scenario));
        ts::return_shared(genesis);

        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let mut reg = ts::take_shared<SealRegistry>(&scenario);
        let mut clock = clock::create_for_testing(ts::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, SATURDAY_MS);
        genesis_seal::mint(&mut reg, &genesis, @0xA, 1, 11, &clock, ts::ctx(&mut scenario));
        ts::return_shared(reg);
        ts::return_shared(genesis);
        clock::destroy_for_testing(clock);
        ts::end(scenario);
    }

    #[test]
    fun a_time_boxed_override_permits_saturday_work() {
        let admin = CROWN;
        let scenario = ts::begin(admin);

        citizen_genesis::test_init(ts::ctx(&mut scenario));
        genesis_seal::test_init(ts::ctx(&mut scenario));

        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let cap = ts::take_from_sender<GenesisSealCap>(&scenario);
        genesis_seal::create_registry(cap, &genesis, CROWN, COUNCIL, ts::ctx(&mut scenario));
        ts::return_shared(genesis);

        // 12h window — under the 72h cap.
        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let mut reg = ts::take_shared<SealRegistry>(&scenario);
        let mut clock = clock::create_for_testing(ts::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, SATURDAY_MS);
        genesis_seal::set_sabbath_override(
            &mut reg, SATURDAY_MS + 43200000, 20, &clock, ts::ctx(&mut scenario),
        );
        genesis_seal::mint(&mut reg, &genesis, @0xA, 1, 21, &clock, ts::ctx(&mut scenario));
        assert!(genesis_seal::total_supply(&reg) == 1, 200);
        ts::return_shared(reg);
        ts::return_shared(genesis);

        clock::destroy_for_testing(clock);
        ts::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 8, location = omokoda::genesis_seal)]
    fun an_override_longer_than_72h_is_rejected() {
        let admin = CROWN;
        let scenario = ts::begin(admin);

        citizen_genesis::test_init(ts::ctx(&mut scenario));
        genesis_seal::test_init(ts::ctx(&mut scenario));

        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let cap = ts::take_from_sender<GenesisSealCap>(&scenario);
        genesis_seal::create_registry(cap, &genesis, CROWN, COUNCIL, ts::ctx(&mut scenario));
        ts::return_shared(genesis);

        ts::next_tx(&mut scenario, admin);
        let mut reg = ts::take_shared<SealRegistry>(&scenario);
        let mut clock = clock::create_for_testing(ts::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, SATURDAY_MS);
        // 30 days out — must abort.
        genesis_seal::set_sabbath_override(
            &mut reg, SATURDAY_MS + 2592000000, 22, &clock, ts::ctx(&mut scenario),
        );
        ts::return_shared(reg);
        clock::destroy_for_testing(clock);
        ts::end(scenario);
    }

    // ===== authentication / one-per-citizen / replay / halt =====

    #[test]
    #[expected_failure(abort_code = 9, location = omokoda::genesis_seal)]
    fun rejects_unusable_authority_addresses() {
        let scenario = ts::begin(CROWN);
        citizen_genesis::test_init(ts::ctx(&mut scenario));
        genesis_seal::test_init(ts::ctx(&mut scenario));

        ts::next_tx(&mut scenario, CROWN);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let cap = ts::take_from_sender<GenesisSealCap>(&scenario);
        genesis_seal::create_registry(cap, &genesis, @0x0, COUNCIL, ts::ctx(&mut scenario));
        ts::return_shared(genesis);
        ts::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3, location = omokoda::genesis_seal)]
    fun unrelated_sender_cannot_mint() {
        let scenario = ts::begin(CROWN);
        citizen_genesis::test_init(ts::ctx(&mut scenario));
        genesis_seal::test_init(ts::ctx(&mut scenario));

        ts::next_tx(&mut scenario, CROWN);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let cap = ts::take_from_sender<GenesisSealCap>(&scenario);
        genesis_seal::create_registry(cap, &genesis, CROWN, COUNCIL, ts::ctx(&mut scenario));
        ts::return_shared(genesis);

        ts::next_tx(&mut scenario, @0xBAD);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let mut reg = ts::take_shared<SealRegistry>(&scenario);
        let mut clock = clock::create_for_testing(ts::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, SUNDAY_MS);
        genesis_seal::mint(&mut reg, &genesis, @0xBAD, 1, 25, &clock, ts::ctx(&mut scenario));
        ts::return_shared(reg);
        ts::return_shared(genesis);
        clock::destroy_for_testing(clock);
        ts::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 5, location = omokoda::genesis_seal)]
    fun a_citizen_cannot_be_sealed_twice() {
        let admin = CROWN;
        let scenario = ts::begin(admin);

        citizen_genesis::test_init(ts::ctx(&mut scenario));
        genesis_seal::test_init(ts::ctx(&mut scenario));

        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let cap = ts::take_from_sender<GenesisSealCap>(&scenario);
        genesis_seal::create_registry(cap, &genesis, CROWN, COUNCIL, ts::ctx(&mut scenario));
        ts::return_shared(genesis);

        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let mut reg = ts::take_shared<SealRegistry>(&scenario);
        let mut clock = clock::create_for_testing(ts::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, SUNDAY_MS);
        genesis_seal::mint(&mut reg, &genesis, @0xA, 3, 30, &clock, ts::ctx(&mut scenario));
        genesis_seal::mint(&mut reg, &genesis, @0xB, 3, 31, &clock, ts::ctx(&mut scenario));
        ts::return_shared(reg);
        ts::return_shared(genesis);
        clock::destroy_for_testing(clock);
        ts::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 4, location = omokoda::genesis_seal)]
    fun a_nonce_cannot_be_reused() {
        let admin = CROWN;
        let scenario = ts::begin(admin);

        citizen_genesis::test_init(ts::ctx(&mut scenario));
        genesis_seal::test_init(ts::ctx(&mut scenario));

        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let cap = ts::take_from_sender<GenesisSealCap>(&scenario);
        genesis_seal::create_registry(cap, &genesis, CROWN, COUNCIL, ts::ctx(&mut scenario));
        ts::return_shared(genesis);

        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let mut reg = ts::take_shared<SealRegistry>(&scenario);
        let mut clock = clock::create_for_testing(ts::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, SUNDAY_MS);
        genesis_seal::mint(&mut reg, &genesis, @0xA, 4, 40, &clock, ts::ctx(&mut scenario));
        genesis_seal::mint(&mut reg, &genesis, @0xB, 5, 40, &clock, ts::ctx(&mut scenario));
        ts::return_shared(reg);
        ts::return_shared(genesis);
        clock::destroy_for_testing(clock);
        ts::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1, location = omokoda::genesis_seal)]
    fun a_halt_stops_minting() {
        let admin = CROWN;
        let scenario = ts::begin(admin);

        citizen_genesis::test_init(ts::ctx(&mut scenario));
        genesis_seal::test_init(ts::ctx(&mut scenario));

        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let cap = ts::take_from_sender<GenesisSealCap>(&scenario);
        genesis_seal::create_registry(cap, &genesis, CROWN, COUNCIL, ts::ctx(&mut scenario));
        ts::return_shared(genesis);

        ts::next_tx(&mut scenario, admin);
        let genesis = ts::take_shared<CitizenGenesis>(&scenario);
        let mut reg = ts::take_shared<SealRegistry>(&scenario);
        let mut clock = clock::create_for_testing(ts::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, SUNDAY_MS);
        genesis_seal::set_halted(&mut reg, true, 50, ts::ctx(&mut scenario));
        genesis_seal::mint(&mut reg, &genesis, @0xA, 6, 51, &clock, ts::ctx(&mut scenario));
        ts::return_shared(reg);
        ts::return_shared(genesis);
        clock::destroy_for_testing(clock);
        ts::end(scenario);
    }
}
