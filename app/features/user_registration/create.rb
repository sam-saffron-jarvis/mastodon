# frozen_string_literal: true

module UserRegistration::Create
  Result = Data.define(:user_row, :invite_request)

  class << self
    def call(user, reason:, validate:, send_confirmation:)
      user.created_at ||= Time.current.floor(6)
      user.updated_at ||= Time.current.floor(6)

      if reason&.text.present?
        Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db|
          row = insert_user(user, validate:, send_confirmation:)
          raise Mastodon::Persistence::Rollback unless row

          request = UserInviteRequest.record_for_registration!(db, user_id: row.id, text: reason.text)
          Result.new(user_row: row, invite_request: request)
        end
      elsif (row = insert_user(user, validate:, send_confirmation:))
        Result.new(user_row: row, invite_request: nil)
      end
    end

    private

    def insert_user(user, validate:, send_confirmation:)
      UserRegistration::Approval.apply_signup_policy(user)
      save_account(user)
      user.generate_confirmation_token if !user.confirmed? && send_confirmation
      user.prepare_for_validation if user.password.present? && user.password_required?
      return if validate && !user.valid?(:create)

      binds = user.attributes_for_database
      user.class.write do |db|
        if user.id.present?
          UserQueries::InsertWithId.call(db, **binds)
        else
          UserQueries::Insert.call(db, **binds.except(:id))
        end
      end
    end

    def save_account(user)
      if (nested = user.take_pending_registration_account)
        account = user.account
        if account.nil?
          account = Account.new(nested)
          user.preload_account(account)
        elsif account.persisted? && nested.any?
          account.assign_attributes(nested)
        end
        save_registration_account!(user, account)
        user.account = account
      elsif user.preloaded?(:account) && (account = user.account)
        save_registration_account!(user, account) unless account.persisted?
        user.account_id = account.id
      end
    end

    def save_registration_account!(user, account)
      return if account.save

      account.errors.each do |error|
        user.errors.add(:"account.#{error.attribute}", error.type, **error.options)
      end
      raise Mastodon::Persistence::RecordInvalid, account
    end
  end
end
