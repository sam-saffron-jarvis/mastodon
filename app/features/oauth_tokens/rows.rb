# frozen_string_literal: true

# The row writer does not decide which changes to save or run token effects.
module OAuthTokens::Rows
  COLUMNS = %i(application_id created_at expires_in last_used_at last_used_ip refresh_token resource_owner_id revoked_at scopes token).freeze
  EMPTY_BINDS = COLUMNS.index_with(nil).freeze
  private_constant :COLUMNS, :EMPTY_BINDS

  def self.insert(db, token)
    binds = encode(token, COLUMNS)
    if token.id.present?
      DoorkeeperQueries::AccessTokenQueries::InsertWithId.call(db, id: token.id, **binds)
    else
      DoorkeeperQueries::AccessTokenQueries::Insert.call(db, **binds)
    end
  end

  def self.update(db, token, columns)
    binds = EMPTY_BINDS.merge(encode(token, columns.map(&:to_sym)))
    DoorkeeperQueries::AccessTokenQueries::UpdateAll.call(db, id: token.id, changed: columns, **binds)
  end

  def self.encode(token, columns)
    columns.index_with do |column|
      case column
      when :created_at, :last_used_at, :revoked_at then token.public_send(column)&.floor(6)
      when :last_used_ip then token.last_used_ip&.to_s
      when :scopes then token[:scopes].to_s
      else token.public_send(column)
      end
    end
  end
  private_class_method :encode
end
