# frozen_string_literal: true

module Posting::ReplyParent
  def self.find!(id, viewer)
    if canonical_id?(id)
      row = read(id.to_i, viewer)
      if row != :retry_lookup
        # Use the parent attributes and decision from the same snapshot. A
        # missing or invisible parent is final, not a reason to read it again.
        raise Mastodon::Persistence::RecordNotFound unless row&.allowed

        return Status.instantiate(row.to_h.except(:allowed))
      end
    end

    parent = Status.find(id)
    raise Mastodon::NotPermittedError unless StatusPolicy.new(viewer, parent).show?

    parent
  end

  def self.canonical_id?(id)
    (id.is_a?(String) || id.is_a?(Integer)) && id.to_s.match?(/\A[1-9]\d{0,18}\z/) && id.to_i < (2**63)
  end
  private_class_method :canonical_id?

  def self.read(id, viewer)
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NativeStatusContextQueries::RootStatus.call(db, id:, viewer_id: viewer.id, viewer_domain: viewer.domain)
    rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
      raise unless QsqlReadFallback.recoverable?(e, db)

      :retry_lookup
    end
  end
  private_class_method :read
end
