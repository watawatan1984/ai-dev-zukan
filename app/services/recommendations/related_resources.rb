module Recommendations
  class RelatedResources
    Recommendation = Data.define(:resource, :score, :reasons)
    KIND_LABELS = {
      "mcp" => "MCP",
      "skill" => "Skill",
      "zenn_article" => "Zenn記事",
      "qiita_article" => "Qiita記事"
    }.freeze

    def self.call(resource:, limit: 4, user: nil)
      new(resource:, limit:, user:).call
    end

    def initialize(resource:, limit:, user:)
      @resource = resource
      @limit = limit.to_i.clamp(1, 12)
      @user = user
    end

    def call
      top = scored_candidates.first(limit)
      records = Resource.where(id: top.map(&:id)).includes(:current_revision).index_by(&:id)

      top.filter_map do |candidate|
        record = records[candidate.id]
        Recommendation.new(resource: record, score: candidate.score, reasons: candidate.reasons) if record
      end
    end

    private

    ScoredCandidate = Data.define(:id, :score, :popularity_score, :published_at, :reasons)
    private_constant :ScoredCandidate

    attr_reader :resource, :limit, :user

    # Every published resource is a candidate, so score on a few small columns and
    # load full records (long summaries included) only for the ones returned.
    def scored_candidates
      candidate_scope.pluck(:id, :kind, :popularity_score, :published_at)
        .filter_map { |id, kind, popularity_score, published_at| score(id:, kind:, popularity_score:, published_at:) }
        .sort_by do |candidate|
          [ -candidate.score, -candidate.popularity_score.to_f, -(candidate.published_at&.to_i || 0), candidate.id ]
        end
    end

    def candidate_scope
      scope = Resource.publicly_visible.where.not(id: resource.id)

      user ? scope.where.not(id: user.hidden_resources.select(:resource_id)) : scope
    end

    def score(id:, kind:, popularity_score:, published_at:)
      categories = shared_names(source_categories, category_ids_by_resource[id])
      tags = shared_names(source_tags, tag_ids_by_resource[id])
      kinds = resource.kind == kind ? [ "同じ#{KIND_LABELS.fetch(kind)}" ] : []

      reasons = { categories:, tags:, kinds: }.compact_blank
      return if reasons.empty?

      score = (categories.size * 4.0) + (tags.size * 5) + (kinds.size * 2)
      ScoredCandidate.new(id:, score:, popularity_score:, published_at:, reasons:)
    end

    def shared_names(source_records, candidate_ids)
      return [] unless candidate_ids

      source_records.select { |record| candidate_ids.include?(record.id) }.map(&:name)
    end

    def source_categories
      @source_categories ||= resource.controlled_categories.sort_by { |category| [ category.position, category.name ] }
    end

    def source_tags
      @source_tags ||= resource.controlled_tags.sort_by { |tag| [ tag.vocabulary_group.to_s, tag.position, tag.name ] }
    end

    def category_ids_by_resource
      @category_ids_by_resource ||= group_ids(
        ResourceCategory.where(category_id: source_categories.map(&:id), resource_id: candidate_scope.select(:id))
          .pluck(:resource_id, :category_id)
      )
    end

    def tag_ids_by_resource
      @tag_ids_by_resource ||= group_ids(
        ControlledResourceTag.where(tag_id: source_tags.map(&:id), resource_id: candidate_scope.select(:id))
          .pluck(:resource_id, :tag_id)
      )
    end

    def group_ids(pairs)
      pairs.group_by(&:first).transform_values { |rows| rows.map(&:last) }
    end
  end
end
