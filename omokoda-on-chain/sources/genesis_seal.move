/// GenesisSeal — one soulbound seal per citizen, bound to a frozen
/// CitizenGenesis root.
///
/// Three design commitments, each fixing a defect in the .oso draft:
///
/// 1. SOULBOUND, type-enforced. `Seal` has `key` but no `store`, so no code
///    path can transfer it after mint. Same precedent as
///    `genesis_flaw::GenesisFlawToken`. (The draft emitted `Transfer` events
///    with no transfer function — an accident, not a decision.)
///
/// 2. TWO GOVERNANCE FLAGS, not one. `halted` stops the world; a time-boxed
///    `sabbath_override_until` (max 72h) permits Saturday work. The draft used
///    a single `emergency_pause` in both `!paused` and `!sabbath`, which made
///    the Saturday path unreachable in every state.
///
/// 3. SNAPSHOT ROOT, not a live re-derivation. The root is frozen when the
///    registry is created and the citizen registry has no mutators, so a
///    future edit cannot brick existing seals. A one-shot publish-time cap
///    prevents anybody from creating competing registries for the same genesis.
///
/// Quorum note: on Sui, 3-of-5 is a native multisig ADDRESS. Implementing a
/// `signers: vector<address>` majority check in Move would be theater -- a
/// transaction exposes exactly one sender. So `crown` and `council` are two
/// addresses, and `council` is expected to be the multisig.
module omokoda::genesis_seal {
    use sui::object::{Self, UID, ID};
    use sui::tx_context::{Self, TxContext};
    use sui::transfer;
    use sui::table::{Self, Table};
    use sui::clock::{Self, Clock};
    use sui::event;
    use omokoda::citizen_genesis::{Self, CitizenGenesis};

    // ===== Errors =====
    const E_HALTED: u64 = 1;
    const E_SABBATH: u64 = 2;
    const E_NOT_AUTHORIZED: u64 = 3;
    const E_NONCE_USED: u64 = 4;
    const E_ALREADY_MINTED: u64 = 5;
    const E_WRONG_GENESIS: u64 = 6;
    const E_ROOT_MISMATCH: u64 = 7;
    const E_OVERRIDE_TOO_LONG: u64 = 8;
    const E_BAD_AUTHORITY: u64 = 9;

    const DAY_MS: u64 = 86400000;
    const MAX_OVERRIDE_MS: u64 = 259200000; // 72h

    /// Minted only at publication and consumed by create_registry; one canonical
    /// seal registry per package instead of unlimited attacker-created copies.
    struct GenesisSealCap has key { id: UID }

    fun init(ctx: &mut TxContext) {
        transfer::transfer(GenesisSealCap { id: object::new(ctx) }, tx_context::sender(ctx));
    }

    struct SealRegistry has key {
        id: UID,
        genesis: ID,
        /// Frozen at creation. Never recomputed.
        root: vector<u8>,
        crown: address,
        council: address,
        halted: bool,
        sabbath_override_until: u64,
        total_supply: u64,
        mint_nonces: Table<u64, bool>,
        admin_nonces: Table<u64, bool>,
        token_by_citizen: Table<u8, ID>,
    }

    /// Soulbound: `key` only. Add `store` only if you decide seals may move —
    /// that is a conscious amendment, not a default.
    struct Seal has key {
        id: UID,
        citizen_id: u8,
        slug: vector<u8>,
        name: vector<u8>,
        role: vector<u8>,
        day: u8,
        uid: vector<u8>,
        registry: ID,
        minted_at_ms: u64,
    }

    // ===== Events =====
    struct RegistryCreated has copy, drop {
        registry: ID,
        genesis: ID,
        root: vector<u8>,
        crown: address,
        council: address,
    }

    struct SealMinted has copy, drop {
        seal: ID,
        citizen_id: u8,
        recipient: address,
        root: vector<u8>,
    }

    struct HaltedSet has copy, drop { enabled: bool, by: address }

    struct SabbathOverrideSet has copy, drop { until_ms: u64, by: address }

    // ===== Creation / binding =====

    /// Bind the one seal collection to CitizenGenesis. The publisher must supply
    /// the one-shot capability; the registry is shared for authorized minting.
    public fun create_registry(
        cap: GenesisSealCap,
        genesis: &CitizenGenesis,
        crown: address,
        council: address,
        ctx: &mut TxContext,
    ) {
        assert!(crown != @0x0 && council != @0x0 && crown != council, E_BAD_AUTHORITY);
        let GenesisSealCap { id } = cap;
        object::delete(id);
        let root = *citizen_genesis::root(genesis);
        let gid = object::id(genesis);

        let reg = SealRegistry {
            id: object::new(ctx),
            genesis: gid,
            root: copy root,
            crown,
            council,
            halted: false,
            sabbath_override_until: 0,
            total_supply: 0,
            mint_nonces: table::new(ctx),
            admin_nonces: table::new(ctx),
            token_by_citizen: table::new(ctx),
        };

        event::emit(RegistryCreated {
            registry: object::id(&reg),
            genesis: gid,
            root,
            crown,
            council,
        });
        transfer::share_object(reg);
    }

    // ===== Governance =====

    public fun set_halted(reg: &mut SealRegistry, enabled: bool, nonce: u64, ctx: &mut TxContext) {
        assert_authorized(reg, ctx);
        consume(&mut reg.admin_nonces, nonce);
        reg.halted = enabled;
        event::emit(HaltedSet { enabled, by: tx_context::sender(ctx) });
    }

    /// Time-boxed: cannot exceed 72h from now, and never shrinks an active
    /// override. Expiry is evaluated against the on-chain Clock at mint time,
    /// so an override cannot silently become a permanent weekday bypass.
    public fun set_sabbath_override(
        reg: &mut SealRegistry,
        until_ms: u64,
        nonce: u64,
        clock: &Clock,
        ctx: &mut TxContext,
    ) {
        let now = clock::timestamp_ms(clock);
        assert_authorized(reg, ctx);
        consume(&mut reg.admin_nonces, nonce);
        assert!(until_ms <= now + MAX_OVERRIDE_MS, E_OVERRIDE_TOO_LONG);
        if (until_ms > reg.sabbath_override_until) {
            reg.sabbath_override_until = until_ms
        };
        event::emit(SabbathOverrideSet {
            until_ms: reg.sabbath_override_until,
            by: tx_context::sender(ctx),
        });
    }

    // ===== Minting =====

    public fun mint(
        reg: &mut SealRegistry,
        genesis: &CitizenGenesis,
        to: address,
        citizen_id: u8,
        nonce: u64,
        clock: &Clock,
        ctx: &mut TxContext,
    ) {
        let now = clock::timestamp_ms(clock);

        // 1. world state
        assert!(!reg.halted, E_HALTED);
        assert!(!(is_sabbath(now) && now > reg.sabbath_override_until), E_SABBATH);

        // 2. authority, then replay
        assert_authorized(reg, ctx);
        consume(&mut reg.mint_nonces, nonce);

        // 3. binding still holds
        assert!(object::id(genesis) == reg.genesis, E_WRONG_GENESIS);
        assert!(*citizen_genesis::root(genesis) == reg.root, E_ROOT_MISMATCH);

        // 4. one per citizen
        assert!(!table::contains(&reg.token_by_citizen, citizen_id), E_ALREADY_MINTED);

        let c = citizen_genesis::citizen(genesis, citizen_id);
        let seal = Seal {
            id: object::new(ctx),
            citizen_id: citizen_genesis::citizen_id(c),
            slug: *citizen_genesis::slug(c),
            name: *citizen_genesis::name(c),
            role: *citizen_genesis::role(c),
            day: citizen_genesis::day(c),
            uid: *citizen_genesis::uid(c),
            registry: object::id(reg),
            minted_at_ms: now,
        };
        let seal_id = object::id(&seal);

        table::add(&mut reg.token_by_citizen, citizen_id, seal_id);
        reg.total_supply = reg.total_supply + 1;

        event::emit(SealMinted {
            seal: seal_id,
            citizen_id,
            recipient: to,
            root: *&reg.root,
        });
        transfer::transfer(seal, to);
    }

    // ===== Internals =====

    /// 1970-01-01 was a Thursday, so weekday = (days + 4) % 7 with 0 = Sunday.
    public fun is_sabbath(now_ms: u64): bool {
        let days = now_ms / DAY_MS;
        ((days + 4) % 7) == 6
    }

    fun assert_authorized(reg: &SealRegistry, ctx: &TxContext) {
        let s = tx_context::sender(ctx);
        assert!(s == reg.crown || s == reg.council, E_NOT_AUTHORIZED);
    }

    /// Global per-registry nonce: consumed once, keyed by value not by signer,
    /// so a different quorum subset cannot replay an old context.
    fun consume(t: &mut Table<u64, bool>, nonce: u64) {
        assert!(!table::contains(t, nonce), E_NONCE_USED);
        table::add(t, nonce, true);
    }

    // ===== Views =====

    public fun root(reg: &SealRegistry): &vector<u8> { &reg.root }
    public fun total_supply(reg: &SealRegistry): u64 { reg.total_supply }
    public fun is_halted(reg: &SealRegistry): bool { reg.halted }
    public fun sabbath_override_until(reg: &SealRegistry): u64 { reg.sabbath_override_until }
    public fun genesis_of(reg: &SealRegistry): ID { reg.genesis }

    public fun token_of(reg: &SealRegistry, citizen_id: u8): ID {
        *table::borrow(&reg.token_by_citizen, citizen_id)
    }

    public fun citizen_id(seal: &Seal): u8 { seal.citizen_id }
    public fun slug(seal: &Seal): &vector<u8> { &seal.slug }
    public fun name(seal: &Seal): &vector<u8> { &seal.name }
    public fun role(seal: &Seal): &vector<u8> { &seal.role }
    public fun day(seal: &Seal): u8 { seal.day }
    public fun uid(seal: &Seal): &vector<u8> { &seal.uid }
    public fun registry_of(seal: &Seal): ID { seal.registry }
    public fun minted_at_ms(seal: &Seal): u64 { seal.minted_at_ms }

    #[test_only]
    public fun test_init(ctx: &mut TxContext) { init(ctx) }
}
