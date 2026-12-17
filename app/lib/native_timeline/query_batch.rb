# frozen_string_literal: true

module NativeTimeline
  # Both paths run the same compiled statements and return the same result shape.
  # The experimental sequential path bypasses the wire pipeline, not decoding,
  # empty-bind short-circuiting, statement caching, or rendering.
  class QueryBatch
    Value = Data.define(:value)
    private_constant :Value

    def self.run(db, pipelined:, &)
      pipelined ? db.pipeline(&) : yield(new(db))
    end

    def initialize(db)
      @db = db
    end

    def call(statement, **binds)
      Value.new(statement.call(@db, **binds))
    end
  end
end
