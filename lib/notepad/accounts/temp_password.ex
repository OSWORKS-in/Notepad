defmodule Notepad.Accounts.TempPassword do
  @moduledoc """
  Temporary passwords made by the app (change request CR-A1), such as
  `MANGO-4829-OTTER`: a word, four digits and a word, easy to read aloud or
  over the phone.

    * The words are plain English words in capitals.
    * The digits are 2 to 9: no 0 or 1, which look like O, I and L.
    * About 2^28 choices. With the lockout (5 tries, then 5 minutes) and a
      password that works once and for at most 7 days, guessing is hopeless.

  The plain text is only returned to the screen that shows it once; it is never
  stored or logged.
  """

  @words ~w(
    ACORN AMBER ANCHOR ANGLE APPLE APRON ARROW ASPEN ATLAS BACON BADGE BAKER BAMBOO BANJO BARN BASIL
    BEACH BEAN BEETLE BELL BENCH BERRY BIRCH BIRD BISON BLAZE BLOOM BOAT BONE BOOK BOOT BRAVE BREAD
    BRICK BRIDGE BROOK BRUSH CABIN CAKE CAMEL CAMP CANDY CANOE CARD CARGO CARROT CASTLE CEDAR CHAIR
    CHALK CHAPEL CHESS CHIMP CIDER CLAM CLAY CLOCK CLOUD CLOVE COAST COBRA COCOA COMET CORAL CORN COUCH
    CRAB CRANE CREEK CROWN CUBE CUMIN CURRY DAISY DANCE DART DEER DELTA DESK DIARY DINGO DOVE DRAGON
    DREAM DRUM DUCK DUNE EAGLE EARTH EASEL ELBOW EMBER FABLE FALCON FARM FEAST FERN FIELD FLAME FLUTE
    FOAM FOREST FORK FROST FRUIT GARDEN GATE GECKO GHOST GIANT GINGER GLOBE GLOVE GOAT GRAPE GRASS GUAVA
    HAMMER HARBOR HAWK HAZEL HEART HERON HIPPO HONEY HORSE HOTEL IGLOO IVORY JADE JAZZ JELLY JEWEL JUICE
    KAYAK KETTLE KITE KIWI KOALA LADDER LAKE LAMP LARK LEMON LILY LIME LION LLAMA LOTUS LYCHEE MAGPIE
    MANGO MAPLE MARBLE MARKET MEADOW MELON MINT MOON MOOSE MOSS MOTH MOUSE MUFFIN MUSEUM NEST NEWT
    NOODLE NOVA NUTMEG OASIS OCEAN OLIVE ONION OPAL ORBIT OTTER PALACE PANDA PAPAYA PAPER PARK PEACH
    PEARL PEPPER PERCH PIANO PILOT PINE PIZZA PLANET PLUM POEM POND PUMA QUAIL QUILT RABBIT RADIO RAIN
    RAVEN REEF RHINO RIVER ROBIN ROCKET ROSE RUBY SAGE SALMON SALT SAND SCARF SEAL SHELL SHOVEL SILK
    SKATE SLATE SNOW SOFA SOUP SPARK SPICE SQUID STAR STONE STORM SUGAR SWAN TABLE TACO TEMPLE THYME
    TIGER TOAST TOMATO TOPAZ TORCH TOWER TRAIL TRAIN TROUT TULIP TUNA TUNNEL TURTLE VALLEY VELVET VIOLIN
    WAFFLE WALNUT WATER WHALE WHEAT WILLOW
  )

  if length(@words) != 256 or length(Enum.uniq(@words)) != 256,
    do: raise("TempPassword needs 256 different words")

  @words List.to_tuple(@words)

  @doc "A new temporary password, for example `\"MANGO-4829-OTTER\"`."
  @spec generate() :: String.t()
  def generate do
    <<w1, w2, d1, d2, d3, d4>> = :crypto.strong_rand_bytes(6)
    digits = for d <- [d1, d2, d3, d4], into: "", do: Integer.to_string(2 + rem(d, 8))
    elem(@words, w1) <> "-" <> digits <> "-" <> elem(@words, w2)
  end

  @doc "The shape of a temporary password, for tests and checks."
  @spec format() :: Regex.t()
  def format, do: ~r/^[A-Z]{4,6}-[2-9]{4}-[A-Z]{4,6}$/
end
