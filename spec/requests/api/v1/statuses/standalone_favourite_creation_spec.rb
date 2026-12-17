# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Favourite transaction boundaries', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:favourites'

  let(:status) { Fabricate(:status) }
  let(:path) { "/api/v1/statuses/#{status.id}/favourite" }

  before do
    path
    headers
  end

  it 'commits before FASP, trends, notification and activity, and emits nothing on repeat', :aggregate_failures do
    effects = observe_create_effects
    expect(Favourites::Queries::Insert).to receive(:call).once.and_call_original

    post path, headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: true, favourites_count: 1)
    expect(token.reload.last_used_at).to be_present
    body = response.body

    post path, headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.body).to eq(body)
    expect(effects).to eq([[:fasp, status.id, 'favourite', 1], [:trends, status.id], [:notification, status.account_id, favourite.id, 'Favourite', 'favourite'], [:activity]])
  end

  it 'updates the index while the row and count are visible in their transaction', :aggregate_failures do
    allow(Chewy).to receive(:enabled?).and_return(true)
    expect(StatusesIndex).to receive(:update_index).with(status) do
      expect(ApplicationRecord.current_transaction).to be_open
      expect(FavouriteRepository.count_for(status.id)).to eq(1)
      expect(status.favourites_count).to eq(1)
    end

    Chewy.strategy(:mastodon) { FavouriteService.new.call(user.account, status) }

    expect(favourite).to be_present
    expect(status.favourites_count).to eq(1)
  end

  it 'does not publish rolled-back favourites, even if the enclosing transaction saw the new count', :aggregate_failures do
    effects = observe_create_effects

    ApplicationRecord.transaction do
      FavouriteService.new.call(user.account, status)
      expect(favourite).to be_present
      expect(status.favourites_count).to eq(1)
      expect(effects).to be_empty
      raise Mastodon::Persistence::Rollback
    end

    expect_no_favourite
    expect(status.favourites_count).to eq(0)
    expect(effects).to be_empty
  end

  it 'publishes on the enclosing transaction commit, not when the repository returns', :aggregate_failures do
    effects = observe_create_effects

    ApplicationRecord.transaction do
      FavouriteService.new.call(user.account, status)
      expect(favourite).to be_present
      expect(effects).to be_empty
    end

    expect(effects).to eq([[:fasp, status.id, 'favourite', 1], [:trends, status.id], [:notification, status.account_id, favourite.id, 'Favourite', 'favourite'], [:activity]])
  end

  it 'keeps the validation error if a winner commits after the raw-key miss', :aggregate_failures do
    actor = user.account
    winner = nil
    request_thread = Thread.current
    allow(Favourites::Queries::Find).to receive(:call).and_wrap_original do |find, db, **binds|
      find.call(db, **binds).tap do |row|
        next unless row.nil? && Thread.current == request_thread && !winner

        winner = on_separate_database_connection(ApplicationRecord) do
          FavouriteService.new.call(Account.find(actor.id), Status.find(status.id))
        end
      end
    end

    post path, headers: headers

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body[:error]).to include('has already been taken')
    expect(favourite.id).to eq(winner.id)
    expect(FavouriteRepository.count_for(status.id)).to eq(1)
    expect(status.reload.favourites_count).to eq(1)
    expect(LocalNotificationWorker).to have_enqueued_sidekiq_job(status.account_id, favourite.id, 'Favourite', 'favourite').once
  end

  it 'rolls back a failed counter write without retrying or running create effects', :aggregate_failures do
    effects = observe_create_effects
    expect(Favourites::Queries::ChangeStat).to receive(:call).once.and_wrap_original do |update, db, **binds|
      update.call(db, **binds)
      db.pg.exec('SELECT 1 / 0').clear
    end

    expect { post path, headers: headers }.to raise_error(PG::DivisionByZero, /division by zero/)

    expect_no_favourite
    expect(effects).to be_empty
  end

  it 'does not publish when PostgreSQL rejects COMMIT', :aggregate_failures do
    effects = observe_create_effects
    expect(Favourites::Queries::ChangeStat).to receive(:call).once.and_wrap_original do |update, db, **binds|
      update.call(db, **binds).tap do
        db.pg.exec('CREATE TEMP TABLE favourite_commit_check (n integer UNIQUE DEFERRABLE INITIALLY DEFERRED) ON COMMIT DROP').clear
        db.pg.exec('INSERT INTO favourite_commit_check (n) VALUES (1), (1)').clear
      end
    end

    post path, headers: headers

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to include(error: 'Duplicate record')
    expect_no_favourite
    expect(effects).to be_empty
  end

  it 'does not retry an uncertain commit or replay its missing effects on the next request', :aggregate_failures do
    effects = observe_create_effects
    lose_commit_reply_after(Favourites::Queries::Insert)

    expect { post path, headers: headers }.to raise_error(Mastodon::Persistence::ConnectionFailed, 'lost favourite COMMIT acknowledgement')

    expect(FavouriteRepository.count_for(status.id)).to eq(1)
    expect(status.reload.favourites_count).to eq(1)
    expect(effects).to be_empty

    post path, headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: true, favourites_count: 1)
    expect(effects).to be_empty
  end

  it 'does not retry a committed favourite after a notification effect raises', :aggregate_failures do
    effects = observe_create_effects
    expect(Favourites::Queries::Insert).to receive(:call).once.and_call_original
    expect(LocalNotificationWorker).to receive(:perform_async).once.and_raise('notification queue failed')

    expect { post path, headers: headers }.to raise_error('notification queue failed')

    expect(FavouriteRepository.count_for(status.id)).to eq(1)
    expect(status.reload.favourites_count).to eq(1)
    expect(effects.map(&:first)).to eq(%i(fasp trends))

    post path, headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: true, favourites_count: 1)
    expect(effects.map(&:first)).to eq(%i(fasp trends))
  end

  def favourite
    FavouriteRepository.find(account_id: user.account_id, status_id: status.id)
  end

  def expect_no_favourite
    expect(favourite).to be_nil
    expect(Status.find(status.id).favourites_count).to eq(0)
  end

  def observe_create_effects
    effects = []
    allow(Mastodon::Feature).to receive(:fasp_enabled?).and_return(true)
    allow(Fasp::AnnounceTrendWorker).to receive(:perform_async).and_wrap_original do |enqueue, status_id, source|
      expect(ApplicationRecord.current_transaction).not_to be_open
      effects << [:fasp, status_id, source, Status.find(status_id).favourites_count]
      enqueue.call(status_id, source)
    end
    allow(Trends.statuses).to receive(:register).and_wrap_original do |register, target|
      effects << [:trends, target.id]
      register.call(target)
    end
    allow(LocalNotificationWorker).to receive(:perform_async).and_wrap_original do |enqueue, *args|
      effects << [:notification, *args]
      enqueue.call(*args)
    end
    allow(ActivityTracker).to receive(:increment).and_wrap_original do |increment, key|
      effects << [:activity] if key == 'activity:interactions'
      increment.call(key)
    end
    effects
  end

  def lose_commit_reply_after(query)
    expect(query).to receive(:call).once.and_wrap_original do |write, db, **binds|
      write.call(db, **binds).tap do
        connection = ApplicationRecord.connection_pool.active_connection
        lost = false
        allow(connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
          commit.call.tap do
            next if lost

            lost = true
            raise Mastodon::Persistence::ConnectionFailed, 'lost favourite COMMIT acknowledgement'
          end
        end
      end
    end
  end
end
