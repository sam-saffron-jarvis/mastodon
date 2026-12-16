# frozen_string_literal: true

module UserPersistence::Rows
  UPDATABLE = (UserPersistence::Queries::InsertColumns - ['created_at']).freeze
  EMPTY_UPDATE_BINDS = UPDATABLE.map(&:to_sym).index_with(nil).freeze
  private_constant :UPDATABLE, :EMPTY_UPDATE_BINDS

  def self.insert(db, user)
    binds = user.attributes_for_database(UserPersistence::Queries::InsertColumns)
    if user.id.present?
      UserPersistence::Queries::InsertWithId.call(db, id: user.id, **binds)
    else
      UserPersistence::Queries::Insert.call(db, **binds)
    end
  end

  def self.check_update_columns!(columns)
    raise ArgumentError, 'unsupported user column' unless (columns - UPDATABLE).empty?
  end

  def self.update_fields(db, id, **fields)
    columns = fields.keys.map(&:to_s)
    check_update_columns!(columns)
    UserPersistence::Queries::Update.call(db, id:, changed: columns, expected_reset_token: nil, **EMPTY_UPDATE_BINDS.merge(fields))
  end

  # The caller owns dirty tracking, credentials and callbacks. Unchanged
  # columns only need placeholder binds, not values from the loaded user.
  def self.update(db, user, columns, expected_reset_token:)
    binds = EMPTY_UPDATE_BINDS.merge(user.attributes_for_database(columns))
    binds[:updated_at] = binds[:updated_at]&.floor(6)
    UserPersistence::Queries::Update.call(db, id: user.id, changed: columns, expected_reset_token:, **binds)
  end
end
