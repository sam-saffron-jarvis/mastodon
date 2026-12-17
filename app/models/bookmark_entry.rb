# frozen_string_literal: true

# A bookmark row without persistence. The `bookmarks` table is read and
# written through BookmarkRepository; this value object is for callers that
# previously received a Bookmark model instance.
class BookmarkEntry
  include ActiveModel::Model

  ACTIVITY_TYPE = 'Bookmark'

  def self.i18n_scope
    :activerecord
  end

  def self.model_name
    @model_name ||= ActiveModel::Name.new(self, nil, ACTIVITY_TYPE)
  end

  attr_accessor :id, :created_at, :updated_at
  attr_writer :account, :status

  def initialize(row = nil, account: nil, status: nil, id: row&.id, account_id: row&.account_id,
                 created_at: row&.created_at, updated_at: row&.updated_at)
    @id = id
    @account_id = account_id
    @status_id = row&.status_id
    @created_at = created_at
    @updated_at = updated_at
    @account = account
    @status = status if status
  end

  def account_id
    @account_id || @account&.id
  end

  def status_id
    @status_id || @status&.id
  end

  def account
    @account ||= Account.find_by(id: account_id)
  end

  def status
    return @status if defined?(@status)

    @status = Status.find_by(id: status_id)
  end
end
