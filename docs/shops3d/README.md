# Oneova 3D Shops

Full-screen 3D showrooms on top of the existing Biz commerce (Stripe escrow) and Live (LiveKit) systems. Nothing here duplicates those; it adds a storefront, 3D product presentation, and the seller setup flow.

## Screens (`lib/shops3d/`)

| Route | Screen | What it does |
|---|---|---|
| `/biz_feed`, `/shops` | `ShopsFeedScreen` | Vertical swipe feed of open shops. Sellers who are live come first, then open shops paged by last update. |
| `/shops/:id` | `ShopStoreScreen` | Storefront page: profile, live status, category filter, full catalog. Works while the seller is offline. |
| `/shops/:id/stage` | `ShopStageScreen` | One shop's stage (from the store page, links, or the seller's preview). |
| `/shops/p/:productId?variant=` | `ShopProductScreen` | Interactive 3D view (rotate, pinch, double-tap focus, AR), options, buy. |
| `/shops/saved` | `SavedProductsScreen` | Your saved products. |
| `/shops/setup` | `ShopSetupWizardScreen` | Seller setup: Identity → Stage → Products → Preview & open. |
| `/shops/product/edit?id=` | `ProductEditorScreen` | Photos, GLB/GLTF upload with live 3D preview, price, stock, options linked to the model's material variants. |

The home Biz tab (`/biz_feed`) opens this feed directly; the old product grid is gone. Sellers get to setup from the **Sell** button on the stage.

### Why the feed's 3D view is not interactive

`model_viewer_plus` runs in a web view that takes every gesture, so an interactive model would stop the vertical swipe. On the feed the model turns by itself and only the visible page loads a web view; the others show the poster, which also keeps slow phones smooth. Tapping the product opens the fully interactive view.

## Data

- `biz_shops/{uid}`: one storefront per seller. The owner writes `name, tagline, bio, avatarUrl, bannerUrl, categories, stage{backdrop,accent,card,autoRotate}, location{lat,lng}, status(draft|open|closed), featuredProductId`. Only the server writes `verified, followersCount, rating, reviewCount`, and the rules enforce that. Escrow already reads `location` here to price delivery.
- `products/{id}`: the shared Biz catalog, also used by checkout and Live. 3D Shops adds `model3dUrl, imageUrls, compareAtPrice, variants[{id,name,colorHex,stock,modelVariant}], sortOrder, active`.
- `users/{uid}/saved_products/{productId}`: private wishlist.
- Storage: `shops/{uid}/brand/*` (images up to 10 MB) and `shops/{uid}/products/{productId}/*` (images up to 10 MB, `.glb/.gltf/.usdz` up to 50 MB). Anyone can read; only the seller writes.

## Trust boundaries

- The app only displays prices and stock. `createOrderCheckout` re-reads the product, validates the chosen `variantId` and its stock (`functions/src/commerce/variant_logic.ts`), and Stripe charges the server-side amount.
- When a payment succeeds, the Stripe webhook lowers product and variant stock in the same transaction that marks the order paid. If two buyers paid for the last unit, the order gets `stockShortfall: true` and the seller is told to fill it or cancel.
- Live status comes from `live_streams` (`status == 'live'`, `hostId`); 3D Shops never writes to it.

## Not built yet (each needs its own decision)

- Live video and chat inside the stage: the stage links to the existing live room (`/live/viewer/:streamId`) instead of embedding a second copy while the live room is being refactored.
- Gifts, shop follow and ratings, reviews, shop reports and moderation queue, seller analytics.
- A web page for `https://oneova.web.app/shops/:id` (the share link opens the app route only).
- Cleanup of photos and models uploaded during an editor session that was cancelled.

## AI 3D and listing help

Sellers can make a 3D model from a product's photos in the product editor and refine it in
`/shops/product/model?id=`; publishing sets `model3dUrl`. Listing help (title, description,
category, tags, translation, policy check) is available through the `productAi` callable.
See [ai-3d/README.md](ai-3d/README.md).
