import 'local_store.dart';
import 'repo.dart';
import '../modules/modules.dart';

/// Ready-made menus a new store can start from (setup wizard). Prices are a starting point in
/// rand; the owner changes them under Menu. Loading a menu never touches items that already exist.
class StarterMenu {
  const StarterMenu(this.key, this.name, this.blurb, this.categories);
  final String key;
  final String name;
  final String blurb;
  final List<StarterCategory> categories;

  int get itemCount => categories.fold(0, (s, c) => s + c.items.length);
}

class StarterCategory {
  const StarterCategory(this.name, this.items, {this.kitchen = true});
  final String name;

  /// [name, price] pairs.
  final List<List<Object>> items;

  /// False for drinks and other items that are not made in the kitchen.
  final bool kitchen;
}

const starterMenus = <StarterMenu>[
  StarterMenu('coffee', 'Coffee shop', 'Coffees, teas, breakfasts, light meals and bakes', [
    StarterCategory('Hot drinks', [
      ['Espresso', 25], ['Americano', 30], ['Cappuccino', 35], ['Latte', 38], ['Flat white', 38],
      ['Hot chocolate', 38], ['Rooibos tea', 22], ['Five Roses tea', 22],
    ], kitchen: false),
    StarterCategory('Cold drinks', [
      ['Iced coffee', 45], ['Milkshake', 45], ['Fresh orange juice', 35], ['Soft drink 330ml', 25], ['Still water 500ml', 18],
    ], kitchen: false),
    StarterCategory('Breakfast', [
      ['Toast and jam', 35], ['Cheese omelette', 65], ['Full breakfast', 95], ['Croissant', 32], ['Yoghurt and granola', 55],
    ]),
    StarterCategory('Light meals', [
      ['Toasted cheese and tomato', 55], ['Chicken mayo sandwich', 65], ['Chicken wrap', 75], ['Greek salad', 70],
    ]),
    StarterCategory('Bakes', [['Muffin', 32], ['Slice of cake', 45], ['Scone with jam and cream', 38]], kitchen: false),
  ]),
  StarterMenu('takeaway', 'Takeaway', 'Burgers, chicken, sides and drinks', [
    StarterCategory('Burgers', [
      ['Beef burger', 65], ['Cheese burger', 75], ['Double burger', 105], ['Chicken burger', 70], ['Veggie burger', 65],
    ]),
    StarterCategory('Chicken', [['2 piece chicken', 55], ['4 piece chicken', 95], ['Chicken wings x6', 75], ['Chicken strips x5', 70]]),
    StarterCategory('Sides', [['Small chips', 25], ['Large chips', 38], ['Onion rings', 32], ['Coleslaw', 22]]),
    StarterCategory('Combos', [['Burger, chips and drink', 99], ['Chicken, chips and drink', 89]]),
    StarterCategory('Drinks', [['Soft drink 330ml', 22], ['Soft drink 2L', 35], ['Still water 500ml', 16], ['Milkshake', 40]],
        kitchen: false),
  ]),
  StarterMenu('restaurant', 'Restaurant', 'Starters, mains, grills, desserts and drinks', [
    StarterCategory('Starters', [['Soup of the day', 65], ['Chicken livers', 75], ['Calamari strips', 85], ['Garlic bread', 45]]),
    StarterCategory('Mains', [
      ['Grilled chicken', 135], ['Fish and chips', 125], ['Pasta of the day', 110], ['Chicken schnitzel', 125], ['Vegetable curry', 105],
    ]),
    StarterCategory('Grills', [['Rump 300g', 195], ['Sirloin 300g', 210], ['Pork ribs 600g', 220], ['Lamb chops', 245]]),
    StarterCategory('Sides', [['Chips', 30], ['Side salad', 35], ['Mashed potato', 30], ['Seasonal vegetables', 35]]),
    StarterCategory('Desserts', [['Malva pudding', 65], ['Ice cream and chocolate sauce', 55], ['Cheesecake', 70]]),
    StarterCategory('Drinks', [
      ['Soft drink 330ml', 28], ['Still water 500ml', 22], ['Sparkling water 500ml', 25], ['Glass of wine', 55], ['Draught beer', 45],
    ], kitchen: false),
  ]),
  StarterMenu('bar', 'Bar or pub', 'Beers, wines, spirits, shooters and pub food', [
    StarterCategory('Beers', [['Draught beer', 40], ['Castle Lager', 32], ['Black Label', 32], ['Craft beer', 55], ['Cider', 38]],
        kitchen: false),
    StarterCategory('Wines', [['House red glass', 50], ['House white glass', 50], ['Bottle of house wine', 180]], kitchen: false),
    StarterCategory('Spirits', [['Brandy single', 30], ['Whisky single', 35], ['Vodka single', 28], ['Gin single', 32], ['Mixer', 18]],
        kitchen: false),
    StarterCategory('Shooters', [['Tequila', 25], ['Jagermeister', 30], ['Springbokkie', 28]], kitchen: false),
    StarterCategory('Pub food', [['Wings x6', 75], ['Nachos', 85], ['Burger and chips', 105], ['Chips', 30]]),
    StarterCategory('Soft drinks', [['Soft drink 330ml', 25], ['Energy drink', 35], ['Still water 500ml', 18]], kitchen: false),
  ]),
  StarterMenu('bakery', 'Bakery or donut shop', 'Donuts, breads, pies and drinks', [
    StarterCategory('Donuts', [
      ['Glazed donut', 18], ['Chocolate donut', 20], ['Filled donut', 22], ['Box of 6 donuts', 99], ['Box of 12 donuts', 185],
    ], kitchen: false),
    StarterCategory('Breads', [['White loaf', 22], ['Brown loaf', 22], ['Rolls x6', 25], ['Garlic loaf', 35]], kitchen: false),
    StarterCategory('Pies', [['Steak pie', 38], ['Chicken pie', 36], ['Pepper steak pie', 40], ['Spinach and feta pie', 36]]),
    StarterCategory('Drinks', [['Coffee', 25], ['Cappuccino', 32], ['Tea', 20], ['Soft drink 330ml', 22]], kitchen: false),
  ]),
];

/// Adds a starter menu as categories and menu items (saved on this device first, so it works
/// offline, and sent to the database with the next sync). Returns how many items were added.
Future<int> loadStarterMenu(StarterMenu menu) async {
  final cats = LocalStore.rows('categories');
  final have = {for (final p in LocalStore.rows('products')) '${p['name']}'.trim().toLowerCase()};
  var catOrder = cats.fold<num>(0, (m, c) => n(c['sort_order']) > m ? n(c['sort_order']) : m).toInt();
  var itemOrder = LocalStore.rows('products').fold<num>(0, (m, p) => n(p['sort_order']) > m ? n(p['sort_order']) : m).toInt();
  final withKitchen = Modules.available;
  var added = 0;
  for (final c in menu.categories) {
    final existing = cats.where((x) => '${x['name']}'.trim().toLowerCase() == c.name.toLowerCase()).toList();
    String catId;
    if (existing.isNotEmpty) {
      catId = existing.first['id'] as String;
    } else {
      catId = LocalStore.newId();
      await LocalStore.insert('categories', {'id': catId, 'name': c.name, 'active': true, 'sort_order': ++catOrder});
    }
    for (final item in c.items) {
      final name = item[0] as String;
      if (have.contains(name.toLowerCase())) continue;
      have.add(name.toLowerCase());
      await LocalStore.insert('products', {
        'id': LocalStore.newId(),
        'category_id': catId,
        'name': name,
        'price': (item[1] as num).toDouble(),
        'active': true,
        'vat_type': 'standard',
        'sort_order': ++itemOrder,
        if (withKitchen) 'send_to_kitchen': c.kitchen,
      });
      added++;
    }
  }
  return added;
}
