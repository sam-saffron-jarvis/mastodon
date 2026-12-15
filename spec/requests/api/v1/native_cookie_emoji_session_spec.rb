# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Cookie custom emoji session reads', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:path) { '/api/v1/custom_emojis' }
  let(:headers) { { 'Accept' => '*/*', 'Content-Type' => 'application/json' } }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    post user_session_path, params: { user: { email: user.email, password: user.password } }
  end

  it 'keeps four independent session reads on a real password login', :aggregate_failures do
    events = capture_notifications('sql.qsql') { read_catalog }

    checkpoints = %w(
      NativeSuggestionsAuthQueries::Owner NativeSuggestionsAuthQueries::OwnerAccount
      NativeCustomEmojiQueries::OwnedActivation NativeCustomEmojiQueries::TrackingActivation
    )
    expect(events.filter_map { |event| event.payload[:label] } & checkpoints).to eq(checkpoints)
    expect(response).to have_http_status(:ok)
    native = response.body

    ClimateControl.modify(QSQL_COOKIE_EMOJI_DIRECT: '0') { read_catalog }

    expect(response).to have_http_status(:ok)
    expect(response.body).to eq(native)
  end

  it 'defers to a custom Warden deserializer' do
    serializer = Warden::SessionSerializer.new(NativeCookieEmojiSession::KEY => :ready, 'rack.session' => { 'warden.user.user.key' => :custom_key })
    serializer.define_singleton_method(:user_deserialize) { |key| key }
    expect(NativeCookieEmojiSession).not_to receive(:deserialize)

    expect(serializer.fetch(:user)).to eq(:custom_key)
  end

  it 'sees an account suspension committed before the activation account read', :aggregate_failures do
    interpose_suspension(NativeSuggestionsAuthQueries::Owner)

    read_catalog

    expect(response).to have_http_status(:forbidden)
  end

  it 'keeps the in-flight account after the activation account read', :aggregate_failures do
    interpose_suspension(NativeSuggestionsAuthQueries::OwnerAccount)

    read_catalog

    expect(response).to have_http_status(:ok)
    expect(user.account.reload).to be_suspended
  end

  it 'preserves the independent session tracking update', :aggregate_failures do
    activation = user.session_activations.sole
    travel_to(2.days.ago) { activation.save! }
    expect(activation.reload.updated_at).to be < 1.day.ago
    expect(NativeCustomEmojiQueries::TrackingActivation).to receive(:call).with(anything, session_id: activation.session_id).once.and_call_original

    read_catalog

    expect(response).to have_http_status(:ok)
    expect(activation.reload.updated_at).to be > 1.minute.ago
  end

  def read_catalog
    ApplicationRecord.connection_pool.release_connection
    get path, headers: headers
  end

  def interpose_suspension(query)
    account_id = user.account_id
    allow(query).to receive(:call).and_wrap_original do |read, db, **binds|
      read.call(db, **binds).tap do
        on_separate_database_connection(Account) { Account.where(id: account_id).update_all(suspended_at: Time.current) }
      end
    end
  end

  it 'records activity through the independent cookie tracking read after the session ages', :aggregate_failures do
    activation = user.session_activations.sole
    attributes = activation.attributes.symbolize_keys.except(:created_at)
    SessionActivation.write do |db|
      SessionActivationQueries::UpdateAll.call(db, **attributes.merge(updated_at: 2.days.ago))
    end
    expect(NativeCustomEmojiQueries::TrackingActivation).to receive(:call).with(anything, session_id: activation.session_id).once.and_call_original

    read_catalog

    expect(response).to have_http_status(:ok)
    expect(activation.reload.updated_at).to be > 1.minute.ago
  end
end
