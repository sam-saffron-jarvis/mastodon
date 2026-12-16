# frozen_string_literal: true

class NotificationMailer < ApplicationMailer
  helper :accounts,
         :statuses,
         :routing

  before_action :process_params
  with_options only: %i(mention favourite reblog quote) do
    before_action :set_status
    after_action :thread_by_conversation!
  end
  before_action :set_account, only: [:follow, :favourite, :reblog, :follow_request]
  after_action :set_list_headers!

  before_deliver :verify_functional_user

  around_action :set_locale

  default to: -> { email_address_with_name(@user.email, @me.username) }

  rescue_from(Mastodon::Persistence::RecordNotFound) { false }

  layout 'mailer'

  def mention
    mail subject: default_i18n_subject(name: @status.account.acct)
  end

  def quote
    mail subject: default_i18n_subject(name: @status.account.acct)
  end

  def follow
    mail subject: default_i18n_subject(name: @account.acct)
  end

  def favourite
    mail subject: default_i18n_subject(name: @account.acct)
  end

  def reblog
    mail subject: default_i18n_subject(name: @account.acct)
  end

  def follow_request
    mail subject: default_i18n_subject(name: @account.acct)
  end

  private

  def process_params
    @notification = params[:notification] || Notifications.find(params[:notification_id])
    @me = params[:recipient] || Account.find(params[:recipient_id])
    @user = @me.user
    if @user.nil? && @me.respond_to?(:id) && @me.id
      @user = User.find_by(account_id: @me.id)
      @me.user = @user if @user
    end
    @type = action_name
    token = if @user.respond_to?(:to_sgid)
              @user.to_sgid(for: 'unsubscribe').to_s
            else
              SignedGlobalID.create(@user, for: 'unsubscribe').to_s
            end
    @unsubscribe_url = unsubscribe_url(token: token, type: @type)
  end

  def set_status
    @status = @notification.target_status || raise(Mastodon::Persistence::RecordNotFound)
  end

  def set_account
    @account = @notification.from_account
  end

  def set_locale(&block)
    locale_for_account(@me, &block)
  end

  def verify_functional_user
    throw(:abort) unless @user.functional?
  end

  def set_list_headers!
    headers(
      'List-ID' => "<#{@type}.#{@me.username}.#{Rails.configuration.x.local_domain}>",
      'List-Unsubscribe-Post' => 'List-Unsubscribe=One-Click',
      'List-Unsubscribe' => "<#{@unsubscribe_url}>"
    )
  end

  def thread_by_conversation!
    return if @status&.conversation.nil?

    conversation_message_id = "<conversation-#{@status.conversation.id}.#{@status.conversation.created_at.to_date}@#{Rails.configuration.x.local_domain}>"

    headers(
      'In-Reply-To' => conversation_message_id,
      'References' => conversation_message_id
    )
  end
end
