# frozen_string_literal: true

module Posting::FederatedUri
  def self.find(uri)
    lookup(Posting::Queries::KeptStatusByUri, uri)
  end

  def self.find_by_author(account_id, uri)
    lookup(Posting::Queries::KeptStatusByUri.variant(:author), uri, account_id:)
  end

  def self.find_for_url(uri, alternate_uri:)
    query = Posting::Queries::KeptStatusByUri
    if alternate_uri
      lookup(query.variant(:alternate_url, :newest), uri, alt_uri: alternate_uri, alt_url: uri)
    else
      lookup(query.variant(:newest), uri)
    end
  end

  def self.exists_for_author?(account_id, uri)
    query = Posting::Queries::KeptStatusIdByUri.variant(:author)
    !Status.read { |db| query.call(db, uri:, account_id:) }.nil?
  end

  def self.ids_for_uris(uris)
    uris = Array(uris).compact
    return [] if uris.empty?

    Status.read { |db| Posting::Queries::KeptStatusIdsByUris.call(db, uris:) }
  end

  def self.taken?(uri, excluding:)
    id = Status.read { |db| Posting::Queries::KeptStatusIdByUri.call(db, uri:) }
    id && id != excluding
  end

  def self.lookup(query, uri, **binds)
    row = Status.read { |db| query.call(db, uri:, **binds) }
    Status.instantiate(row.to_h) if row
  end
  private_class_method :lookup
end
