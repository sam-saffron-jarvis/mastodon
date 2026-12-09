# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Standalone favourite creation', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:favourites') }
  let(:status) { Fabricate(:status) }
  let(:path) { "/api/v1/statuses/#{status.id}/favourite" }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:opt_in_headers) { headers.merge('X-Qsql-Write' => '1') }

  around do |example|
    pools = HomeTimelineDatabase.instance_variable_get(:@pools)
    writer_config = HomeTimelineDatabase.instance_variable_get(:@writer_config)
    config = ApplicationRecord.connection_pool.db_config
    pool = HomeTimelineDatabase.send(:build_pool, config, Rails.application.config.qsql)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, config)
    HomeTimelineDatabase.instance_variable_set(:@pools, { writing: pool, reading: pool }.freeze)
    ClimateControl.modify(QSQL_FAVOURITE_CREATE_EXPERIMENT: '1', QSQL_FAVOURITE_CREATE_ZERO_AR_EXPERIMENT: '0') { example.run }
  ensure
    HomeTimelineDatabase.instance_variable_set(:@pools, pools)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, writer_config)
    pool&.disconnect!
  end

  before do
    allow(Chewy).to receive(:enabled?).and_return(false)
    allow(HomeTimelineDatabase).to receive(:with_favourite_creation_writer).and_call_original
    path
    opt_in_headers
  end

  it 'commits before FASP, trends, notification and activity, and emits nothing on repeat', :aggregate_failures do
    check_independent_insert
    effects = observe_create_effects
    allow(NativeApiAuth).to receive(:lookup).and_call_original
    allow(FavouriteQueries::FindStandalone).to receive(:call).and_call_original
    allow(FavouriteQueries::Find).to receive(:call).and_call_original

    post path, headers: opt_in_headers

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(favourited: true, favourites_count: 1)
    expect(token.reload.last_used_at).to be_present
    expect(FavouriteQueries::FindStandalone).to have_received(:call).once
    body = response.body

    post path, headers: opt_in_headers

    expect(response).to have_http_status(200)
    expect(response.body).to eq(body)
    expect(NativeApiAuth).to_not have_received(:lookup)
    expect(HomeTimelineDatabase).to have_received(:with_favourite_creation_writer).twice
    expect(FavouriteQueries::Insert).to have_received(:call).once
    expect(FavouriteQueries::FindStandalone).to have_received(:call).with(anything, account_id: user.account_id, status_id: status.id, author_id: status.account_id).twice
    expect(FavouriteQueries::Find).to_not have_received(:call)
    favourite = FavouriteRepository.find(account_id: user.account_id, status_id: status.id)
    expect(effects).to eq([[:fasp, status.id, 'favourite', 1], [:trends, status.id], [:notification, status.account_id, favourite.id, 'Favourite', 'favourite'], [:activity]])
  end

  it 'does not enter the writer without both opt-ins', :aggregate_failures do
    ClimateControl.modify(QSQL_FAVOURITE_CREATE_EXPERIMENT: nil) { post path, headers: opt_in_headers }
    expect(response).to have_http_status(200)
    post path, headers: headers
    expect(response).to have_http_status(200)
    expect(HomeTimelineDatabase).to_not have_received(:with_favourite_creation_writer)
  end

  it 'runs show authorization before scope checking, even on the opt-in request', :aggregate_failures do
    status.account.block!(user.account)
    token.update!(scopes: 'read')

    post path, headers: opt_in_headers

    expect(response).to have_http_status(404)
    expect(HomeTimelineDatabase).to_not have_received(:with_favourite_creation_writer)
  end

  it 'keeps stock scope checking for a visible status', :aggregate_failures do
    token.update!(scopes: 'read')

    post path, headers: opt_in_headers

    expect(response).to have_http_status(403)
    expect(FavouriteRepository.count_for(status.id)).to eq(0)
    expect(HomeTimelineDatabase).to_not have_received(:with_favourite_creation_writer)
  end

  it 'runs favourite authorization even when the raw-key row already exists', :aggregate_failures do
    Fabricate(:favourite, account: user.account, status: status)
    user.account.block!(status.account)

    post path, headers: opt_in_headers

    expect(response).to have_http_status(403)
    expect(FavouriteRepository.count_for(status.id)).to eq(1)
    expect(HomeTimelineDatabase).to_not have_received(:with_favourite_creation_writer)
  end

  it 'keeps boosts on stock and does not treat a canonical-key hit as a raw-key hit', :aggregate_failures do
    Fabricate(:favourite, account: user.account, status: status)
    boost = Fabricate(:status, reblog: status)

    post "/api/v1/statuses/#{boost.id}/favourite", headers: opt_in_headers

    expect(response).to have_http_status(422)
    expect(FavouriteRepository.count_for(status.id)).to eq(1)
    expect(HomeTimelineDatabase).to_not have_received(:with_favourite_creation_writer)
  end

  it 'declines targets with a stored non-plain association before any direct write', :aggregate_failures do
    status.tags << Fabricate(:tag)
    allow(FavouriteRepository).to receive(:create!).and_call_original

    post path, headers: opt_in_headers

    expect(response).to have_http_status(200)
    expect(response.parsed_body[:tags]).to_not be_empty
    expect(HomeTimelineDatabase).to have_received(:with_favourite_creation_writer).once
    expect(FavouriteRepository).to have_received(:create!).once
  end

  it 'does not admit an existing raw-key row on a target with a silent mention', :aggregate_failures do
    Fabricate(:favourite, account: user.account, status: status)
    Fabricate(:mention, account: user.account, status: status, silent: true)
    effects = observe_create_effects
    allow(FavouriteQueries::FindStandalone).to receive(:call).and_call_original
    allow(FavouriteQueries::Find).to receive(:call).and_call_original
    allow(FavouriteQueries::Insert).to receive(:call).and_call_original

    post path, headers: opt_in_headers

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(favourited: true, favourites_count: 1, mentions: [])
    expect(FavouriteQueries::FindStandalone).to have_received(:call).once
    expect(FavouriteQueries::Find).to have_received(:call).with(anything, account_id: user.account_id, status_id: status.id).once
    expect(FavouriteQueries::Insert).to_not have_received(:call)
    expect(effects).to be_empty
  end

  it 'leaves indexed writes in the stock transaction', :aggregate_failures do
    allow(Chewy).to receive(:enabled?).and_return(true)
    allow(StatusesIndex).to receive(:update_index).with(status) do
      expect(ApplicationRecord.current_transaction).to be_open
      expect(FavouriteRepository.count_for(status.id)).to eq(1)
    end

    Chewy.strategy(:mastodon) { FavouriteService.new.call(user.account, status, standalone: true) }

    expect(HomeTimelineDatabase).to_not have_received(:with_favourite_creation_writer)
    expect(StatusesIndex).to have_received(:update_index).with(status).once
  end

  it 'keeps an enclosing Rails transaction and does not announce a rolled-back favourite', :aggregate_failures do
    effects = observe_create_effects

    ApplicationRecord.transaction do
      FavouriteService.new.call(user.account, status, standalone: true)
      expect(FavouriteRepository.count_for(status.id)).to eq(1)
      raise ActiveRecord::Rollback
    end

    expect(FavouriteRepository.count_for(status.id)).to eq(0)
    expect(effects.map(&:first)).to eq(%i(trends notification activity))
    expect(HomeTimelineDatabase).to_not have_received(:with_favourite_creation_writer)
  end

  it 'keeps the stock taken error if a writer inserts after the raw-key miss', :aggregate_failures do
    actor = user.account
    allow(FavouriteRepository).to receive(:create!).and_call_original
    allow(FavouriteQueries::FindStandalone).to receive(:call).and_wrap_original do |find, db, **binds|
      find.call(db, **binds).tap do |row|
        FavouriteRepository.create!(account: actor, status: status) if row && row.id.nil?
      end
    end
    allow(LocalNotificationWorker).to receive(:perform_async).and_call_original

    post path, headers: opt_in_headers

    expect(response).to have_http_status(422)
    expect(response.parsed_body[:error]).to include('has already been taken')
    expect(status.reload.favourites_count).to eq(1)
    expect(FavouriteRepository).to have_received(:create!).once # Only the intervening writer.
    expect(LocalNotificationWorker).to_not have_received(:perform_async)
  end

  it 'rolls back a failed counter write without retrying or running create effects', :aggregate_failures do
    effects = observe_create_effects
    allow(FavouriteRepository).to receive(:create!).and_call_original
    allow(FavouriteQueries::ChangeStat).to receive(:call).and_wrap_original do |update, db, **binds|
      update.call(db, **binds)
      db.pg.exec('SELECT 1 / 0')
    end

    expect { post path, headers: opt_in_headers }.to raise_error(PG::DivisionByZero)
    expect(FavouriteRepository.count_for(status.id)).to eq(0)
    expect(status.reload.favourites_count).to eq(0)
    expect(FavouriteRepository).to_not have_received(:create!)
    expect(FavouriteQueries::ChangeStat).to have_received(:call).once
    expect(effects).to be_empty
  end

  it 'does not retry an uncertain commit or replay its missing effects on a subsequent request', :aggregate_failures do
    effects = observe_create_effects
    allow(FavouriteRepository).to receive(:create!).and_call_original
    simulate_lost_commit_acknowledgement

    expect { post path, headers: opt_in_headers }.to raise_error(PG::ConnectionBad, 'lost commit acknowledgement')
    expect(FavouriteRepository.count_for(status.id)).to eq(1)

    post path, headers: opt_in_headers

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(favourited: true, favourites_count: 1)
    expect(FavouriteRepository).to_not have_received(:create!)
    expect(effects).to be_empty
  end

  def check_independent_insert
    allow(FavouriteQueries::Insert).to receive(:call).and_wrap_original do |insert, db, **binds|
      # Stock policy has already run, but the mutation must use another backend.
      ApplicationRecord.with_connection do |connection|
        expect(db.pg.backend_pid).to_not eq(connection.raw_connection.backend_pid)
      end
      insert.call(db, **binds)
    end
  end

  def observe_create_effects
    effects = []
    allow(Mastodon::Feature).to receive(:fasp_enabled?).and_return(true)
    allow(Fasp::AnnounceTrendWorker).to receive(:perform_async).and_wrap_original do |enqueue, status_id, source|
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

  def simulate_lost_commit_acknowledgement
    allow(HomeTimelineDatabase).to receive(:with_favourite_creation_writer).and_wrap_original do |writer, &write|
      writer.call do |db|
        allow(db).to receive(:transaction).and_wrap_original do |transaction, &operation|
          transaction.call(&operation)
          raise PG::ConnectionBad, 'lost commit acknowledgement'
        end
        write.call(db)
      end
    end
  end
end
