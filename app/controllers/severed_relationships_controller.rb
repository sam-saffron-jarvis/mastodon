# frozen_string_literal: true

class SeveredRelationshipsController < ApplicationController
  layout 'admin'

  before_action :authenticate_user!

  before_action :set_event, only: [:following, :followers]

  def index
    @events = AccountRelationshipSeveranceEvent.for_account(current_account.id)
  end

  def following
    respond_to do |format|
      format.csv { send_data following_data, filename: }
    end
  end

  def followers
    respond_to do |format|
      format.csv { send_data followers_data, filename: }
    end
  end

  private

  def set_event
    @event = AccountRelationshipSeveranceEvent.fetch_for_account!(current_account.id, params[:id])
  end

  def following_data
    CSV.generate(headers: ['Account address', 'Show boosts', 'Notify on new posts', 'Languages'], write_headers: true) do |csv|
      @event.following_export_rows.each do |follow|
        csv << [acct(follow), follow.show_reblogs, follow.notify, follow.languages&.join(', ')]
      end
    end
  end

  def followers_data
    CSV.generate(headers: ['Account address'], write_headers: true) do |csv|
      @event.followers_export_rows.each do |follow|
        csv << [acct(follow)]
      end
    end
  end

  def acct(row)
    "#{row.username}@#{row.domain || Rails.configuration.x.local_domain}"
  end

  def filename
    "#{action_name}-#{@event.identifier}.csv"
  end
end
