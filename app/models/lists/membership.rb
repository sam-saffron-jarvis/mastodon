# frozen_string_literal: true

module Lists
  # Native replacement for the retired ListAccount Active Record model. The
  # model name stays "ListAccount" so the existing activerecord locale entries
  # ("is already on the list", "must be a followed account") keep applying.
  class Membership
    include ActiveModel::Model
    include ActiveModel::Attributes
    include ActiveModel::Validations::Callbacks

    attribute :id, :integer, limit: 8
    attribute :list_id, :integer, limit: 8
    attribute :account_id, :integer, limit: 8
    attribute :follow_id, :integer, limit: 8
    attribute :follow_request_id, :integer, limit: 8

    CURSOR_TYPE = ActiveModel::Type::Integer.new(limit: 8)
    private_constant :CURSOR_TYPE

    validate :validate_account_uniqueness
    validate :validate_relationship
    before_validation :set_follow, unless: :list_owner_account_is_account?

    def self.model_name
      @model_name ||= ActiveModel::Name.new(self, nil, 'ListAccount')
    end

    class << self
      def i18n_scope = :activerecord

      def create!(list:, account:)
        membership = new(list:, account:)
        membership.save!
        membership
      end

      def exists?(id: nil, list_id: nil, account_id: nil)
        if id
          normalized = id.is_a?(Integer) ? id : Lists::List.cast_id(id)
          return false unless normalized

          ListQueries.db { |db| ListQueries::MembershipExistsById.call(db, id: normalized) }.present?
        else
          ListQueries.db do |db|
            ListQueries::MembershipExists.call(db, list_id:, account_id:).present?
          end
        end
      end

      def clear_owned_lists(account_id)
        ListQueries.db { |db| ListQueries::DeleteMembershipsForOwnedLists.call(db, account_id:) }
      end

      def all
        rows = ListQueries.db { |db| ListQueries::AllMemberships.call(db) }
        rows.map { |row| from_row(row) }
      end

      def visible_accounts(list_id, limit:, max_id:, since_id:)
        rows = if limit.nil?
                 ListQueries.db { |db| ListQueries::Members.call(db, list_id:) }
               else
                 visible_page(list_id, limit, max_id, since_id)
               end
        rows.map do |row|
          Account.instantiate(row.account_attributes).tap do |account|
            account.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
            account.preload_user(User.instantiate(row.owner_attributes))
          end
        end
      end

      def for_list(list_id)
        rows = ListQueries.db { |db| ListQueries::MembershipRowsForList.call(db, list_id:) }
        rows.map { |row| from_row(row) }
      end

      def find(id)
        normalized = id.is_a?(Integer) ? id : Lists::List.cast_id(id)
        return unless normalized

        from_row(ListQueries.db { |db| ListQueries::MembershipById.call(db, id: normalized) })
      end

      def for_account(account_id)
        rows = ListQueries.db { |db| ListQueries::MembershipRowsForAccount.call(db, account_id:) }
        rows.map { |row| from_row(row) }
      end

      def lists_for_follow_ids(follow_ids)
        for_follow_ids(follow_ids).map(&:last)
      end

      def for_follow_ids(follow_ids)
        rows = ListQueries.db do |db|
          ListQueries::MembershipsWithListsForFollowIds.call(db, follow_ids:)
        end
        rows.map { |row| [from_row(membership_attributes(row)), Lists::List.from_row(list_attributes(row))] }
      end

      def from_row(row)
        new(attributes_from_row(row))
      end

      def attributes_from_row(row)
        attributes = row.to_h
        membership = {
          id: attributes[:id] || attributes[:membership_id],
          list_id: attributes[:list_id] || attributes[:membership_list_id],
          account_id: attributes[:account_id] || attributes[:membership_account_id],
          follow_id: attributes.fetch(:follow_id, attributes[:membership_follow_id]),
          follow_request_id: attributes.fetch(:follow_request_id, attributes[:membership_follow_request_id]),
        }
        membership[:follow_id] = attributes[:membership_follow_id] if attributes.key?(:membership_follow_id)
        membership[:follow_request_id] = attributes[:membership_follow_request_id] if attributes.key?(:membership_follow_request_id)
        membership
      end

      def list_attributes(row)
        attributes = row.to_h
        {
          id: attributes[:id],
          account_id: attributes[:account_id],
          title: attributes[:title],
          replies_policy: attributes[:replies_policy],
          exclusive: attributes[:exclusive],
          created_at: attributes[:created_at],
          updated_at: attributes[:updated_at],
        }
      end

      private

      def visible_page(list_id, limit, max_id, since_id)
        parts = []
        binds = { list_id:, limit: }
        if max_id.present?
          parts << :before
          binds[:max_id] = CURSOR_TYPE.serialize(max_id)
        end
        if since_id.present?
          parts << :after
          binds[:since_id] = CURSOR_TYPE.serialize(since_id)
        end
        return [] if binds.value?(nil)

        ListQueries.db { |db| ListQueries::MemberPage.variant(*parts).call(db, **binds) }
      end

      def membership_attributes(row)
        attributes = row.to_h
        {
          id: attributes[:membership_id],
          list_id: attributes[:membership_list_id],
          account_id: attributes[:membership_account_id],
          follow_id: attributes[:membership_follow_id],
          follow_request_id: attributes[:membership_follow_request_id],
        }
      end
    end

    def list
      @list ||= Lists::List.find!(list_id) if list_id
    end

    def list=(value)
      @list = value
      self.list_id = value&.id
    end

    def account
      @account ||= Account.find(account_id) if account_id
    end

    def account=(value)
      @account = value
      self.account_id = value&.id
    end

    def follow
      @follow ||= Follow.find_by(id: follow_id) if follow_id
    end

    def follow_request
      @follow_request ||= FollowRequests.find(follow_request_id) if follow_request_id
    end

    def follow=(value)
      @follow = value
      self.follow_id = value&.id
    end

    def follow_request=(value)
      @follow_request = value
      self.follow_request_id = value&.id
    end

    def persisted?
      id.present?
    end

    def new_record?
      !persisted?
    end

    def save!
      account.save! if account&.new_record?
      self.account_id = account.id if account
      raise Mastodon::Persistence::RecordInvalid, self unless valid?

      inserted_id = ListQueries.db do |db|
        ListQueries::InsertMembership.call(
          db, list_id:, account_id:, follow_id:, follow_request_id:
        )
      end
      self.id = inserted_id
      self
    end

    private

    def validate_account_uniqueness
      return if list_id.nil? || account_id.nil?

      taken = ListQueries.db do |db|
        ListQueries::MembershipTaken.call(db, list_id:, account_id:, id:)
      end
      errors.add(:account_id, :taken) if taken.present?
    end

    def validate_relationship
      return if list_owner_account_is_account?

      errors.add(:account_id, :must_be_following) if follow_id.nil? && follow_request_id.nil?
      errors.add(:follow, :invalid) if follow_id.present? && follow.target_account_id != account_id
      errors.add(:follow_request, :invalid) if follow_request_id.present? && follow_request.target_account_id != account_id
    end

    def list_owner_account_is_account?
      list.account_id == account_id
    end

    def set_follow
      self.follow = Follow.find_by(account_id: list.account_id, target_account_id: account.id)
      self.follow_request = FollowRequests.find_pair(list.account_id, account.id) if follow.nil?
    end
  end
end
