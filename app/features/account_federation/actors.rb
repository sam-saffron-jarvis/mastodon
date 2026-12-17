# frozen_string_literal: true

module AccountFederation::Actors
  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  private_constant :ID_TYPE

  def self.by_uri(uri)
    row = Account.read { |db| AccountFederation::Queries::ByUri.call(db, uri:) }
    Account.instantiate(row&.account_attributes)
  end

  def self.by_invalidated_handle(username)
    id = ID_TYPE.cast(username)
    return if id.nil?

    row = Account.read { |db| AccountFederation::Queries::InvalidatedById.call(db, id:) }
    return unless row && id.to_s == username

    Account.instantiate(row.account_attributes)
  end

  def self.refresh_target(raw_id)
    id = ID_TYPE.cast(raw_id)
    return if id.nil?

    Account.read { |db| AccountFederation::Queries::RefreshTarget.call(db, id:) }
  end
end
