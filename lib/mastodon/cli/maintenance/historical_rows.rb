# frozen_string_literal: true

module Mastodon::CLI
  class Maintenance
    # Historical schema rows. Do not route these operations through current
    # application models, which expect current columns, callbacks and indexes.
    class AccountConversation < ApplicationRecord; end
    class AccountDeletionRequest < ApplicationRecord; end
    class AccountNote < ApplicationRecord; end
    class Conversation < ApplicationRecord; end
    class EmailDomainBlock < ApplicationRecord; end
    class Status < ApplicationRecord; end
    class StatusPin < ApplicationRecord; end
    class Poll < ApplicationRecord; end
    class Report < ApplicationRecord; end
    class Tombstone < ApplicationRecord; end
    class Follow < ApplicationRecord; end
    class FollowRequest < ApplicationRecord; end
    class Block < ApplicationRecord; end
    class Mute < ApplicationRecord; end
    class ConversationMute < ApplicationRecord; end
    class AccountIdentityProof < ApplicationRecord; end
    class AccountModerationNote < ApplicationRecord; end
    class AccountPin < ApplicationRecord; end
    class ListAccount < ApplicationRecord; end
    class PollVote < ApplicationRecord; end
    class Mention < ApplicationRecord; end
    class NotificationPermission < ApplicationRecord; end
    class NotificationRequest < ApplicationRecord; end
    class AccountDomainBlock < ApplicationRecord; end
    class AnnouncementReaction < ApplicationRecord; end
    class FeaturedTag < ApplicationRecord; end
    class CustomEmoji < ApplicationRecord; end
    class CustomEmojiCategory < ApplicationRecord; end
    class WebauthnCredential < ApplicationRecord; end
    class FollowRecommendationSuppression < ApplicationRecord; end
    class CanonicalEmailBlock < ApplicationRecord; end
    class Appeal < ApplicationRecord; end
    class Webhook < ApplicationRecord; end
    class SeveredRelationship < ApplicationRecord; end
    class TagFollow < ApplicationRecord; end

    class UnavailableDomain < ApplicationRecord
      after_destroy_commit { Rails.cache.delete('unavailable_domains') }
    end

    class DomainBlock < ApplicationRecord
      enum :severity, { silence: 0, suspend: 1, noop: 2 }
      scope :by_severity, -> { in_order_of(:severity, %w(noop silence suspend)).order(:domain) }
    end

    class PreviewCard < ApplicationRecord
      self.inheritance_column = false
    end

    class MediaAttachment < ApplicationRecord
      self.inheritance_column = nil
    end

    class Notification < ApplicationRecord
      self.inheritance_column = nil
    end

    class BulkImport < ApplicationRecord
      self.inheritance_column = nil
    end

    class SoftwareUpdate < ApplicationRecord
      self.inheritance_column = nil
    end

    class AccountStat < ApplicationRecord
      belongs_to :account, inverse_of: :account_stat
    end

    # This CLI operates on historical schemas and intentionally does not run
    # current application callbacks/queries during deduplication.
    module InteractionRows
      BATCH_SIZE = 1000

      def self.move(connection, table_name, column, source, destination)
        table = Arel::Table.new(table_name)
        batch = table.project(table[:id]).where(table[column].eq(source)).order(table[:id].asc).take(BATCH_SIZE)
        loop do
          ids = connection.select_values(batch)
          ids.each do |id|
            update = Arel::UpdateManager.new.table(table)
            update.set([[table[column], Arel::Nodes.build_quoted(destination)], [table[:updated_at], Arel::Nodes.build_quoted(Time.current)]])
            update.where(table[:id].eq(id))
            # Contain a uniqueness conflict in its own savepoint: rows after a
            # skipped duplicate still need to be moved.
            connection.transaction(requires_new: true) { connection.update(update) }
          rescue ActiveRecord::RecordNotUnique
            next
          end
          break if ids.size < BATCH_SIZE

          batch = table.project(table[:id]).where(table[column].eq(source))
            .where(table[:id].gt(ids.last)).order(table[:id].asc).take(BATCH_SIZE)
        end
      end
    end

    module BookmarkRows
      def self.move(connection, column, source, destination)
        InteractionRows.move(connection, :bookmarks, column, source, destination)
      end
    end

    # Dummy class, to make migration possible across version changes
    class Account < ApplicationRecord
      has_one :user, inverse_of: :account
      has_one :account_stat, inverse_of: :account

      scope :local, -> { where(domain: nil) }

      def local?
        domain.nil?
      end

      def acct
        local? ? username : "#{username}@#{domain}"
      end

      def db_table_exists?(table)
        ActiveRecord::Base.connection.table_exists?(table)
      end

      # This is a duplicate of the Account::Merging concern because we need it
      # to be independent from code version.
      def merge_with!(other_account)
        # Since it's the same remote resource, the remote resource likely
        # already believes we are following/blocking, so it's safe to
        # re-attribute the relationships too. However, during the presence
        # of the index bug users could have *also* followed the reference
        # account already, therefore mass update will not work and we need
        # to check for (and skip past) uniqueness errors

        owned_classes = [
          Status, StatusPin, MediaAttachment, Poll, Report, Tombstone, :favourites,
          Follow, FollowRequest, Block, Mute,
          AccountModerationNote, AccountPin, AccountStat, ListAccount,
          PollVote, Mention
        ]
        owned_classes << AccountDeletionRequest if db_table_exists?(:account_deletion_requests)
        owned_classes << AccountNote if db_table_exists?(:account_notes)
        owned_classes << FollowRecommendationSuppression if db_table_exists?(:follow_recommendation_suppressions)
        owned_classes << AccountIdentityProof if db_table_exists?(:account_identity_proofs)
        owned_classes << Appeal if db_table_exists?(:appeals)
        owned_classes << BulkImport if db_table_exists?(:bulk_imports)
        owned_classes << TagFollow if db_table_exists?(:tag_follows)

        owned_classes.each do |klass|
          if klass == :favourites
            self.class.with_connection { |connection| InteractionRows.move(connection, :favourites, :account_id, other_account.id, id) }
            next
          end

          klass.where(account_id: other_account.id).find_each do |record|
            record.update_attribute(:account_id, id)
          rescue ActiveRecord::RecordNotUnique
            next
          end
        end

        from_classes = [Notification]
        from_classes << NotificationPermission if db_table_exists?(:notification_permissions)
        from_classes << NotificationRequest if db_table_exists?(:notification_requests)

        from_classes.each do |klass|
          klass.where(from_account_id: other_account.id).find_each do |record|
            record.update_attribute(:from_account_id, id)
          rescue ActiveRecord::RecordNotUnique
            next
          end
        end

        target_classes = [Follow, FollowRequest, Block, Mute, AccountModerationNote, AccountPin]
        target_classes << AccountNote if db_table_exists?(:account_notes)

        target_classes.each do |klass|
          klass.where(target_account_id: other_account.id).find_each do |record|
            record.update_attribute(:target_account_id, id)
          rescue ActiveRecord::RecordNotUnique
            next
          end
        end

        if db_table_exists?(:canonical_email_blocks)
          CanonicalEmailBlock.where(reference_account_id: other_account.id).find_each do |record|
            record.update_attribute(:reference_account_id, id)
          end
        end

        if db_table_exists?(:appeals)
          Appeal.where(account_warning_id: other_account.id).find_each do |record|
            record.update_attribute(:account_warning_id, id)
          end
        end

        if db_table_exists?(:severed_relationships)
          SeveredRelationship.where(local_account_id: other_account.id).reorder(nil).find_each do |record|
            record.update_attribute(:local_account_id, id)
          rescue ActiveRecord::RecordNotUnique
            next
          end

          SeveredRelationship.where(remote_account_id: other_account.id).reorder(nil).find_each do |record|
            record.update_attribute(:remote_account_id, id)
          rescue ActiveRecord::RecordNotUnique
            next
          end
        end
      end
    end

    class User < ApplicationRecord
      belongs_to :account, inverse_of: :user
    end
  end
end
