# frozen_string_literal: true

# == Schema Information
#
# Table name: mentions
#
#  id         :bigint(8)        not null, primary key
#  silent     :boolean          default(FALSE), not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#  status_id  :bigint(8)        not null
#

class Mention < ApplicationRecord
  include Mention::NativeQuoteAccess

  # Keep Rails' validator and decorate only the marked record's final query.
  class UniquenessValidator < ActiveRecord::Validations::UniquenessValidator
    private

    def scope_relation(record, relation)
      relation = super
      record.native_quote_silent_access? ? Mention::NativeQuoteAccess.validation_relation(relation) : relation
    end
  end

  belongs_to :account, inverse_of: :mentions
  belongs_to :status

  has_one :notification, as: :activity, dependent: :destroy

  validates :account_id, uniqueness: { scope: :status_id }

  scope :active, -> { where(silent: false) }
  scope :silent, -> { where(silent: true) }

  delegate(
    :username,
    :acct,
    to: :account,
    prefix: true
  )
end
