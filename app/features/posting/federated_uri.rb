# frozen_string_literal: true

module Posting::FederatedUri
  def self.taken?(uri, excluding:)
    id = Status.read { |db| Posting::Queries::KeptStatusIdByUri.call(db, uri:) }
    id && id != excluding
  end
end
