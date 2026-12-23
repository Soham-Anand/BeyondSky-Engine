import Testing
@testable import BeyondSky

private struct Health: Component {
    var value: Int = 100
    init() {}
    init(_ value: Int) { self.value = value }
}

private struct Position: Component {
    var x: Float = 0
    init() {}
    init(_ x: Float) { self.x = x }
}

private struct PlayerTag: TagComponent {
    init() {}
}

@Suite("ECS World")
struct WorldTests {
    @Test func newEntityIsAliveAndCounted() {
        let world = World()
        let entity = world.createEntity()
        #expect(world.isAlive(entity))
        #expect(world.entityCount == 1)
    }

    @Test func setThenGetReturnsTheComponent() {
        let world = World()
        let entity = world.createEntity()
        world.set(Health(42), for: entity)
        #expect(world.get(Health.self, for: entity)?.value == 42)
        #expect(world.has(Health.self, for: entity))
        #expect(!world.has(Position.self, for: entity))
    }

    @Test func setOverwritesAnExistingComponent() {
        let world = World()
        let entity = world.createEntity()
        world.set(Health(1), for: entity)
        world.set(Health(2), for: entity)
        #expect(world.get(Health.self, for: entity)?.value == 2)
    }

    @Test func addingAComponentKeepsTheOthers() {
        let world = World()
        let entity = world.createEntity()
        world.set(Health(7), for: entity)
        world.set(Position(3), for: entity)
        #expect(world.get(Health.self, for: entity)?.value == 7)
        #expect(world.get(Position.self, for: entity)?.x == 3)
    }

    @Test func removingAComponentKeepsTheOthers() {
        let world = World()
        let entity = world.createEntity()
        world.set(Health(7), for: entity)
        world.set(Position(3), for: entity)
        world.remove(Health.self, for: entity)
        #expect(!world.has(Health.self, for: entity))
        #expect(world.get(Position.self, for: entity)?.x == 3)
    }

    @Test func destroyingAMiddleEntityKeepsTheOthersCorrect() {
        // Swap-removal moves the last entity into the freed row. Its record has to be
        // repaired, or it would read someone else's data.
        let world = World()
        let a = world.createEntity()
        let b = world.createEntity()
        let c = world.createEntity()
        world.set(Health(1), for: a)
        world.set(Health(2), for: b)
        world.set(Health(3), for: c)

        world.destroyEntity(a)

        #expect(!world.isAlive(a))
        #expect(world.get(Health.self, for: b)?.value == 2)
        #expect(world.get(Health.self, for: c)?.value == 3)

        world.set(Health(30), for: c)
        #expect(world.get(Health.self, for: b)?.value == 2)
        #expect(world.get(Health.self, for: c)?.value == 30)
    }

    @Test func migrationOfAMiddleEntityKeepsTheOthersCorrect() {
        let world = World()
        let a = world.createEntity()
        let b = world.createEntity()
        let c = world.createEntity()
        for (entity, value) in [(a, 1), (b, 2), (c, 3)] {
            world.set(Health(value), for: entity)
        }

        world.set(Position(9), for: a) // a leaves the Health-only archetype

        #expect(world.get(Health.self, for: a)?.value == 1)
        #expect(world.get(Health.self, for: b)?.value == 2)
        #expect(world.get(Health.self, for: c)?.value == 3)
    }

    @Test func queriesSeeAddedAndRemovedEntities() {
        let world = World()
        let query = world.query(Health.self)
        #expect(query.matchCount == 0)

        let a = world.createEntity()
        world.set(Health(1), for: a)
        #expect(query.matchCount == 1)

        let b = world.createEntity()
        world.set(Health(2), for: b)
        #expect(query.matchCount == 2)

        world.destroyEntity(a)
        #expect(query.matchCount == 1)
    }

    @Test func queryChunksExposeTheStoredValues() {
        let world = World()
        for value in 1...3 {
            let entity = world.createEntity()
            world.set(Health(value), for: entity)
        }

        var total = 0
        world.query(Health.self).forEach { chunk in
            chunk.withColumn(Health.self) { values in
                total += values.reduce(0) { $0 + $1.value }
            }
        }
        #expect(total == 6)
    }

    @Test func queriesCanExcludeAComponent() {
        let world = World()
        let player = world.createEntity()
        world.set(Position(1), for: player)
        world.set(PlayerTag(), for: player)
        let other = world.createEntity()
        world.set(Position(2), for: other)

        #expect(world.query(Position.self).matchCount == 2)
        #expect(world.query(Position.self).without(PlayerTag.self).matchCount == 1)
    }

    @Test func tagsCarryNoPayloadButAreRemembered() {
        let world = World()
        let entity = world.createEntity()
        world.set(PlayerTag(), for: entity)
        #expect(world.has(PlayerTag.self, for: entity))
        world.remove(PlayerTag.self, for: entity)
        #expect(!world.has(PlayerTag.self, for: entity))
    }

    @Test func staleHandlesStayDeadAfterTheSlotIsReused() {
        let world = World()
        let old = world.createEntity()
        world.set(Health(1), for: old)
        world.destroyEntity(old)

        let fresh = world.createEntity()
        world.set(Health(99), for: fresh)

        #expect(!world.isAlive(old))
        #expect(world.get(Health.self, for: old) == nil)
        #expect(world.get(Health.self, for: fresh)?.value == 99)
    }

    @Test func removeAllKillsEveryEntityAndAllowsNewOnes() {
        let world = World()
        let entities = (0..<5).map { _ in world.createEntity() }
        for entity in entities { world.set(Health(1), for: entity) }

        world.removeAll()

        #expect(world.entityCount == 0)
        #expect(world.query(Health.self).matchCount == 0)
        #expect(entities.allSatisfy { !world.isAlive($0) })

        let fresh = world.createEntity()
        world.set(Health(5), for: fresh)
        #expect(world.entityCount == 1)
        #expect(entities.allSatisfy { !world.isAlive($0) || $0 == fresh })
        #expect(world.get(Health.self, for: fresh)?.value == 5)
    }
}
