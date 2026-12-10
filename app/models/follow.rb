# frozen_string_literal: true

# == Schema Information
#
# Table name: follows
#
#  id                :bigint(8)        not null, primary key
#  languages         :string           is an Array
#  notify            :boolean          default(FALSE), not null
#  show_reblogs      :boolean          default(TRUE), not null
#  uri               :string
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  account_id        :bigint(8)        not null
#  target_account_id :bigint(8)        not null
#

class Follow < ApplicationRecord
  include Paginable
  include RelationshipCacheable
  include RateLimitable
  include FollowLimitable
  include Follow::NativeInsert
  include Follow::NativeDelete

  rate_limit by: :account, family: :follows

  belongs_to :account
  belongs_to :target_account, class_name: 'Account'

  has_one :notification, as: :activity, dependent: :destroy

  class UniquenessValidator < ActiveRecord::Validations::UniquenessValidator
    def validate_each(record, attribute, value)
      return super unless record.standalone_pair_validation
      if record.standalone_pair_validation == :typed && NativeFollowPairValidation.validate_without_lease(record, attribute, value, options)
        return
      end

      # Rails borrows once to construct the comparison and again for exists?.
      # Keep both on one temporary lease without changing its relation or cache.
      record.class.with_connection { super }
    end

    private

    def scope_relation(record, relation)
      relation = super
      return relation unless record.standalone_pair_validation == :typed && record.instance_of?(Follow) && record.new_record?
      return relation unless options == { scope: :target_account_id }

      NativeFollowPairValidation.validation_relation(relation)
    end
  end
  private_constant :UniquenessValidator

  validates :account_id, uniqueness: { scope: :target_account_id }
  validates :languages, language: true

  attr_reader :standalone_pair_validation, :standalone_pair_read_db

  scope :recent, -> { reorder(id: :desc) }

  def valid_for_standalone_write?(typed_pair: false, pair_read_db: nil)
    previous = @standalone_pair_validation
    previous_db = @standalone_pair_read_db
    @standalone_pair_validation = typed_pair ? :typed : :stock
    @standalone_pair_read_db = pair_read_db
    valid?
  ensure
    @standalone_pair_validation = previous
    @standalone_pair_read_db = previous_db
  end

  def local?
    false # Force uri_for to use uri attribute
  end

  def revoke_request!
    FollowRequests.create!(account: account, target_account: target_account, show_reblogs: show_reblogs, notify: notify, languages: languages, uri: uri)
    destroy!
  end

  before_validation :set_uri, on: :create
  after_create :increment_cache_counters
  after_destroy :remove_endorsements
  after_destroy :decrement_cache_counters
  after_commit :invalidate_follow_recommendations_cache
  after_commit :invalidate_hash_cache

  private

  def set_uri
    self.uri = ActivityPub::TagManager.instance.generate_uri_for(self) if uri.nil?
  end

  def remove_endorsements
    AccountPin.where(target_account_id: target_account_id, account_id: account_id).delete_all
  end

  def increment_cache_counters
    account&.increment_count!(:following_count)
    target_account&.increment_count!(:followers_count)
  end

  def decrement_cache_counters
    account&.decrement_count!(:following_count)
    target_account&.decrement_count!(:followers_count)
  end

  def invalidate_hash_cache
    return if account.local? && target_account.local?

    Rails.cache.delete("followers_hash:#{target_account_id}:#{account.synchronization_uri_prefix}")
  end

  def invalidate_follow_recommendations_cache
    Rails.cache.delete("follow_recommendations/#{account_id}")
  end
end
