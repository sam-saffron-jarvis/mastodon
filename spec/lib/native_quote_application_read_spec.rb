# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeApiAuth, :clean_committed_records, use_transactional_tests: false do
  describe '.quote_create_application' do
    let(:model) { Doorkeeper::Application }
    let(:pool) { model.connection_pool }
    let(:statement) { NativeApiAuthQueries::FindApplication.variant }
    let!(:application) { Fabricate(:application, name: 'Application – original', confidential: false) }
    let!(:token) { Fabricate(:accessible_access_token, application:) }

    before do
      allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
      model.load_schema
      model.primary_key
      pool.release_connection
      pool.clear_query_cache
    end

    def fresh_token(app_id = application.id)
      Doorkeeper::AccessToken.instantiate(token.attributes.merge('application_id' => app_id))
    end

    def application_load
      capture_notifications('sql.active_record') { yield }.find { |event| event.payload[:name] == 'Doorkeeper::Application Load' }.payload
    end

    def rename_elsewhere
      Thread.new do
        model.with_connection { model.where(id: application.id).update_all(name: 'Changed elsewhere') }
      end.value
    end

    it 'fills the exact stock result despite unrelated cache entries, without a Rails checkout', :aggregate_failures do
      model.cache do
        stock_application = nil
        stock = application_load { stock_application = fresh_token.application }
        key = stock.values_at(:sql, :binds)
        stock_result = pool.query_cache[key]
        pool.clear_query_cache
        Block.exists?(account_id: -1)
        pool.release_connection
        expect(HomeTimelineDatabase.status_creation_reader_available?(model)).to be(false)
        expect(HomeTimelineDatabase.quote_application_reader_available?).to be(true)
        expect(statement).to receive(:compile!).once.and_call_original
        allow(pool).to receive(:checkout).and_call_original

        owner = fresh_token
        events = capture_notifications('instantiation.active_record') do
          expect(described_class.quote_create_application(owner).attributes).to eq(stock_application.attributes)
        end
        expect(events).to be_empty
        expect(owner.association(:application)).to be_loaded
        expect(pool).not_to have_received(:checkout)
        expect(pool.query_cache[key]).to have_attributes(columns: stock_result.columns, rows: stock_result.rows,
                                                         column_types: stock_result.column_types, affected_rows: stock_result.affected_rows)

        expect(rename_elsewhere).to eq(1)
        event = application_load { expect(fresh_token.application.name).to eq(application.name) }
        expect(event).to include(cached: true)
      end
      expect(model.uncached { fresh_token.application.name }).to eq('Changed elsewhere')
    end

    it 'uses the stock snapshot and reloads after a write clears the cache', :aggregate_failures do
      allow(statement).to receive(:compile!).and_call_original

      model.cache do
        expect(fresh_token.application.name).to eq(application.name)
        pool.release_connection
        expect(rename_elsewhere).to eq(1)

        expect(described_class.quote_create_application(fresh_token).name).to eq(application.name)
        expect(statement).not_to have_received(:compile!)

        model.where(id: application.id).update_all(name: 'Changed here')
        pool.release_connection
        expect(described_class.quote_create_application(fresh_token).name).to eq('Changed here')
        expect(statement).to have_received(:compile!).once
      end
    end

    it 'fills a stock cache entry for an absent application', :aggregate_failures do
      id = -application.id
      expect(statement).to receive(:compile!).once.and_call_original

      model.cache do
        owner = fresh_token(id)
        expect(described_class.quote_create_application(owner)).to be_nil
        expect(owner.association(:application)).to be_loaded
        Thread.new { model.with_connection { Fabricate(:application, id:) } }.value

        event = application_load { expect(fresh_token(id).application).to be_nil }
        expect(event).to include(cached: true, row_count: 0)
      end
      expect(model.uncached { fresh_token(id).application.id }).to eq(id)
    end

    it 'uses a stock cached absence but sees the insert when caching is disabled', :aggregate_failures do
      id = -application.id
      allow(statement).to receive(:compile!).and_call_original

      model.cache do
        expect(fresh_token(id).application).to be_nil
        pool.release_connection
        Thread.new { model.with_connection { Fabricate(:application, id:) } }.value
        owner = fresh_token(id)

        expect(described_class.quote_create_application(owner)).to be_nil
        expect(owner.association(:application)).to be_loaded
        expect(statement).not_to have_received(:compile!)
        expect(model.uncached { described_class.quote_create_application(fresh_token(id)).id }).to eq(id)
        expect(statement).to have_received(:compile!).once
        expect(fresh_token(id).application).to be_nil
      end
    end

    it 'keeps the association on stock while the Rails adapter is leased', :aggregate_failures do
      expect(statement).not_to receive(:compile!)

      model.with_connection do
        event = application_load { expect(described_class.quote_create_application(fresh_token)).to eq(application) }
        expect(event).not_to include(cached: true)
      end
    end

    it 'preserves a global scope on the application lookup' do
      expect(statement).not_to receive(:compile!)

      model.where(id: 0).scoping(all_queries: true) do
        expect(described_class.quote_create_application(fresh_token)).to be_nil
      end
    end
  end
end
