# frozen_string_literal: true

module OAuthTokens::Reuse
  def self.match(model, application, scopes, owner_id:, custom_attributes:, include_expired:)
    limit = Doorkeeper.configuration.token_lookup_batch_size
    binds = { application_id: application&.id, resource_owner_id: owner_id, limit: }
    binds[:now] = Time.now.utc unless include_expired
    custom_matching = custom_attributes && Doorkeeper.config.custom_access_token_attributes.present?
    best = nil
    matched_token = nil

    loop do
      parts = []
      parts << :unexpired unless include_expired
      parts << :after if binds.key?(:after_id)
      rows = model.read { |db| Queries::Candidates.variant(*parts).call(db, **binds) }
      break if rows.empty?

      rows.each do |row|
        # Scanning by ID preserves the first token when timestamps tie.
        next if best && best.created_at >= row.created_at

        candidate_scopes = Doorkeeper::OAuth::Scopes.from_string(row.scopes)
        next unless model.scopes_match?(candidate_scopes, scopes, application&.scopes)

        candidate = model.instantiate(row.to_h) if custom_matching
        next if custom_matching && !model.custom_attributes_match?(candidate, custom_attributes)

        best = row
        matched_token = candidate
      end
      break if rows.size < limit

      binds[:after_id] = rows.last.id
    end

    # Use the same snapshot that won the comparison. Re-fetching by ID would
    # split the eligibility check from the credential returned to Doorkeeper.
    matched_token || (best && model.instantiate(best.to_h))
  end
end
