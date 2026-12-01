/// CitizenGenesis — the immutable nine-citizen registry that GenesisSeal binds to.
///
/// Sealed by construction: this module exposes NO mutating entry point after
/// `init`. Once published, `root` cannot change, so a seal bound to it can
/// never be invalidated by someone editing the registry afterwards.
///
/// `root` = sha3_256 over the nine `uid`s concatenated in ascending id order.
/// Each `uid` = sha3_256(id_byte || slug), so the registry is reproducible from
/// its own contents rather than from constants pasted out of a doc.
///
/// `day` is the Koodu day index: 0 = Sunday .. 6 = Saturday, 7 = Unbound.
module omokoda::citizen_genesis {
    use sui::object::{Self, UID};
    use sui::tx_context::{Self, TxContext};
    use sui::transfer;
    use sui::table::{Self, Table};
    use std::hash;
    use sui::event;
    use std::vector;

    const CITIZEN_COUNT: u64 = 9;

    struct Citizen has store, copy, drop {
        id: u8,
        slug: vector<u8>,
        name: vector<u8>,
        role: vector<u8>,
        day: u8,
        uid: vector<u8>,
    }

    struct CitizenGenesis has key {
        id: UID,
        root: vector<u8>,
        count: u64,
        citizens: Table<u8, Citizen>,
    }

    struct GenesisSeeded has copy, drop {
        root: vector<u8>,
        count: u64,
    }

    fun init(ctx: &mut TxContext) {
        let mut citizens = table::new<u8, Citizen>(ctx);
        let mut acc = vector::empty<u8>();

        // Weekday assignments match src/koodu/{sunday..saturday}.json.
        seed(&mut citizens, &mut acc, 1, b"esu",      b"Esu",      b"Crossroads",    0);
        seed(&mut citizens, &mut acc, 2, b"sango",    b"Sango",    b"Justice",       1);
        seed(&mut citizens, &mut acc, 3, b"osun",     b"Osun",     b"Prosperity",    2);
        seed(&mut citizens, &mut acc, 4, b"yemoja",   b"Yemoja",   b"Health",        3);
        seed(&mut citizens, &mut acc, 5, b"oya",      b"Oya",      b"Transformation",4);
        seed(&mut citizens, &mut acc, 6, b"ogun",     b"Ogun",     b"Forge",         5);
        seed(&mut citizens, &mut acc, 7, b"obatala",  b"Obatala",  b"Council",       6);
        seed(&mut citizens, &mut acc, 8, b"orunmila", b"Orunmila", b"Witness",       7);
        seed(&mut citizens, &mut acc, 9, b"bino",     b"Bino",     b"Architect",     7);

        let root = hash::sha3_256(acc);
        event::emit(GenesisSeeded { root: copy root, count: CITIZEN_COUNT });
        transfer::share_object(CitizenGenesis {
            id: object::new(ctx),
            root,
            count: CITIZEN_COUNT,
            citizens,
        });
    }

    fun seed(
        t: &mut Table<u8, Citizen>,
        acc: &mut vector<u8>,
        id: u8,
        slug: vector<u8>,
        name: vector<u8>,
        role: vector<u8>,
        day: u8,
    ) {
        let mut pre = vector::empty<u8>();
        vector::push_back(&mut pre, id);
        vector::append(&mut pre, copy slug);
        let uid = hash::sha3_256(pre);
        vector::append(acc, copy uid);
        table::add(t, id, Citizen { id, slug, name, role, day, uid });
    }

    // ===== Views (no mutators exist, by design) =====

    public fun root(g: &CitizenGenesis): &vector<u8> { &g.root }
    public fun count(g: &CitizenGenesis): u64 { g.count }

    public fun citizen(g: &CitizenGenesis, id: u8): &Citizen {
        table::borrow(&g.citizens, id)
    }

    public fun citizen_id(c: &Citizen): u8 { c.id }
    public fun slug(c: &Citizen): &vector<u8> { &c.slug }
    public fun name(c: &Citizen): &vector<u8> { &c.name }
    public fun role(c: &Citizen): &vector<u8> { &c.role }
    public fun day(c: &Citizen): u8 { c.day }
    public fun uid(c: &Citizen): &vector<u8> { &c.uid }

    #[test_only]
    public fun test_init(ctx: &mut TxContext) { init(ctx) }
}
