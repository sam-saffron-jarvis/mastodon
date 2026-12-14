# frozen_string_literal: true

module AccountAliases
  Queries = AccountAliasQueries
  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  PG_ERRORS = {
    PG::UniqueViolation => Mastodon::Persistence::RecordNotUnique,
    PG::NotNullViolation => Mastodon::Persistence::NotNullViolation,
    PG::ForeignKeyViolation => Mastodon::Persistence::InvalidForeignKey,
    PG::CheckViolation => Mastodon::Persistence::CheckViolation,
    PG::ExclusionViolation => Mastodon::Persistence::ExclusionViolation,
    PG::NumericValueOutOfRange => Mastodon::Persistence::RangeError,
    PG::StringDataRightTruncation => Mastodon::Persistence::ValueTooLong,
    PG::TRSerializationFailure => Mastodon::Persistence::SerializationFailure,
    PG::TRDeadlockDetected => Mastodon::Persistence::Deadlocked,
    PG::QueryCanceled => Mastodon::Persistence::QueryCanceled,
  }.freeze

  Entry = Data.define(:id, :acct) do
    def pretty_acct
      username, domain = acct.split('@', 2)
      domain.nil? ? username : "#{username}@#{Addressable::IDNA.to_unicode(domain)}"
    end
  end

  class Form
    include ActiveModel::Model
    include ActiveModel::Attributes
    include ActiveModel::Attributes::Normalization
    include ActiveModel::Validations::Callbacks

    attr_accessor :account
    attr_reader :id

    attribute :acct, :string, default: ''
    attribute :uri, :string, default: ''
    normalizes :acct, with: ->(acct) { acct.strip.delete_prefix('@') }

    before_validation :set_uri
    validates :acct, presence: true, domain: { acct: true }
    validate :validate_uri_uniqueness
    validate :validate_target_account

    def self.model_name
      @model_name ||= ActiveModel::Name.new(self, nil, 'AccountAlias')
    end

    def self.i18n_scope = :activerecord

    # Action View displays the submitted value on validation failure; only
    # validation, lookup, and persistence use the normalized handle.
    def acct_before_type_cast = @attributes['acct'].value_before_type_cast

    def save
      AccountAliases.transaction do |db|
        # Match the Rails save transaction, including resolver work performed
        # during validation before the alias exists.
        raise Mastodon::Persistence::Rollback unless valid?

        id = Queries::Insert.call(db, account_id: account.id, acct: acct, uri: uri, now: Time.current.floor(6))
        # Keep the stock non-bang Account update and its validation/callbacks.
        # A false update result did not abort the alias insert.
        account.update(also_known_as: account.also_known_as + [uri])
        @id = id
        true
      end || false
    end

    def save!
      raise Mastodon::Persistence::RecordInvalid, self unless save

      true
    end

    private

    def set_uri
      target = ResolveAccountService.new.call(acct)
      self.uri = ActivityPub::TagManager.instance.uri_for(target) unless target.nil?
    rescue Webfinger::Error, *Mastodon::HTTP_CONNECTION_ERRORS, Mastodon::Error
      # Validation will take care of it.
    end

    def validate_uri_uniqueness
      errors.add(:uri, :taken, value: uri) if AccountAliases.exists?(account.id, uri)
    end

    def validate_target_account
      if uri.blank?
        errors.add(:acct, I18n.t('migrations.errors.not_found'))
      elsif ActivityPub::TagManager.instance.uri_for(account) == uri
        errors.add(:acct, I18n.t('migrations.errors.move_to_self'))
      end
    end
  end

  class << self
    def for_account(account_id)
      with_db do |db|
        Queries::ForAccount.call(db, account_id:).map { |row| Entry.new(id: row.id, acct: row.acct) }
      end
    end

    def exists?(account_id, uri)
      with_db { |db| !Queries::Exists.call(db, account_id:, uri:).nil? }
    end

    def count_for_uri(account_id, uri)
      with_db { |db| Queries::CountForUri.call(db, account_id:, uri:) }
    end

    def destroy!(account, id)
      # Like CollectionProxy#find, the scoped lookup precedes the destroy
      # transaction. Keep Rails' bigint casting for IDs from the route.
      alias_id = cast_id(id)
      row = with_db { |db| Queries::Find.call(db, account_id: account.id, id: alias_id) } if alias_id
      unless row
        message = "Couldn't find AccountAlias with 'id'=#{id.inspect} [WHERE \"account_aliases\".\"account_id\" = $1]"
        raise Mastodon::Persistence::RecordNotFound.new(message, 'AccountAlias', 'id', id)
      end

      transaction { |db| destroy_row(db, account, row) }
    end

    # Preserve the dependent callback in its Account destroy slot, separate
    # from service purge. The FK still handles rows arriving after this read.
    def destroy_for_account(account)
      return if account.id.nil?

      with_db do |db|
        Queries::ForDestroy.call(db, account_id: account.id).each { |row| destroy_row(db, account, row) }
      end
    end

    # DeleteAccountService already resets also_known_as when retaining the
    # owner. Match its in_batches.delete_all without running row callbacks.
    def purge(account_id)
      with_db do |db|
        db = db.unprepared
        after_id = nil
        loop do
          ids = if after_id
                  Queries::PurgeIds.variant(:after).call(db, account_id:, after_id:)
                else
                  Queries::PurgeIds.call(db, account_id:)
                end
          break if ids.empty?

          if ids.one?
            Queries::Delete.call(db, account_id:, id: ids.first)
          else
            Queries::PurgeBatch.call(db, account_id:, ids:)
          end
          break if ids.size < Queries::PURGE_BATCH_SIZE

          after_id = ids.last
        end
      end
    end

    def transaction(&block)
      translate_errors { Qsql.source.transaction(connection_owner: ApplicationRecord, &block) }
    end

    private

    def cast_id(id)
      ID_TYPE.serialize(id)
    rescue ActiveModel::RangeError
      nil
    end

    def destroy_row(db, account, row)
      Queries::Delete.call(db, account_id: account.id, id: row.id)
      account.update(also_known_as: account.also_known_as.reject { |uri| uri == row.uri })
    end

    def with_db(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def translate_errors
      yield
    rescue PG::Error => e
      target = PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
      raise unless target

      raise target, "#{e.class}: #{e.message}"
    end
  end
end
