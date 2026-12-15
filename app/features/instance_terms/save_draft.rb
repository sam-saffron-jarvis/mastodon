# frozen_string_literal: true

module InstanceTerms::SaveDraft
  # A draft can only be published once. The UPDATE also checks its state in
  # case this form was opened before someone else published the same draft.
  def self.call(terms, attributes:, publish:, actor_id:)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do
      terms.published_at = Time.now.utc if publish
      next false unless terms.update(attributes)

      Admin::ActionLog.create!(account_id: actor_id, action: :publish, target: terms) if publish
      true
    end
  end
end
