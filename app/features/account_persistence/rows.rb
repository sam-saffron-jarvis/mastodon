# frozen_string_literal: true

# Encode typed row values without knowing which callbacks will run or which
# association objects are loaded. Keep dirty-column selection with Account.
module AccountPersistence::Rows
  UPDATABLE = (AccountPersistence::Queries::InsertColumns - ['created_at']).freeze
  EMPTY_UPDATE_BINDS = UPDATABLE.map(&:to_sym).index_with(nil).freeze
  private_constant :UPDATABLE, :EMPTY_UPDATE_BINDS

  def self.insert(db, account)
    binds = attributes(account, AccountPersistence::Queries::InsertColumns)
    if account.id.present?
      AccountPersistence::Queries::InsertWithId.call(db, id: account.id, **binds)
    else
      AccountPersistence::Queries::Insert.call(db, **binds)
    end
  end

  def self.check_update_columns!(columns)
    raise ArgumentError, 'unsupported account column' unless (columns - UPDATABLE).empty?
  end

  def self.update(db, account, columns)
    binds = EMPTY_UPDATE_BINDS.merge(attributes(account, columns))
    binds[:updated_at] = binds[:updated_at]&.floor(6)
    AccountPersistence::Queries::Update.call(db, id: account.id, changed: columns, **binds)
  end

  def self.attributes(account, columns)
    # Let qsql encode JSONB; pre-encoding stores a JSON string, not an array.
    columns.to_h { |column| [column.to_sym, account[column]] }
  end
  private_class_method :attributes
end
