# chako_compat.rb  （ツクールプレーヤーが毎回置く）
# ツクールXP/VX 当時の Ruby 1.8 にあって、今の Ruby に無いメソッドを足す。
# 既にあるものは上書きしない。

class String
  # 1.8: "a\nb".to_a => ["a\n", "b"]、"" => []
  def to_a
    lines.to_a
  end unless method_defined?(:to_a)

  # 1.8: String#each は 1 行ずつ
  def each(*args, &blk)
    each_line(*args, &blk)
  end unless method_defined?(:each)
end

class Object
  # 1.8: Object#to_a => [self]
  def to_a
    [self]
  end unless method_defined?(:to_a)
end

class Array
  def nitems
    compact.size
  end unless method_defined?(:nitems)

  def indexes(*i)
    values_at(*i)
  end unless method_defined?(:indexes)

  def indices(*i)
    values_at(*i)
  end unless method_defined?(:indices)
end

class Hash
  def indexes(*k)
    values_at(*k)
  end unless method_defined?(:indexes)

  def indices(*k)
    values_at(*k)
  end unless method_defined?(:indices)
end
